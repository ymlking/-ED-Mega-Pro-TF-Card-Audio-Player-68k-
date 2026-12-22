; ==============================================================================
; MD EverDrive Audio - 终极纯 68000 绞肉机架构 (0中断 / 0漂移 / 156周期定宽)
; 彻底抹平所有克隆机/组装机的硬件总线惩罚差异，支持 NTSC/PAL 自适应热切换
; ==============================================================================

    include "config.inc"        

; ====================================================
; 内存变量与缓冲分配 (死锁寄存器专用)
; ====================================================
RING_BUF_BASE     equ $FF2800    
RING_BUF_MASK     equ $0FFF      
NTSC_CYCLES       equ 156        ; 目标 49.2kHz (保持不动，保护物理码率)
JOY_TICK_MAX      equ 205        ; 49292 / 240 ≈ 205 (跟随 UI 时钟等比微调)
SEC_TICK_MAX      equ 49292      ; 实际音频码率，之前是因为周期问题造成的误差

VAR_PLAY_STATE    equ $FF2004    
VAR_JOY_STATE     equ $FF2006    
VAR_JOY_EDGE      equ $FF2008    
VAR_CUR_TRACK     equ $FF200A    
VAR_TRACK_REQ     equ $FF200C    
VAR_FILE_POS      equ $FF2010    
VAR_REPEAT_BTN    equ $FF2014    
VAR_REPEAT_TIMER  equ $FF2016    
VAR_LAST_SEC      equ $FF2018    
VAR_PLAY_SEC      equ $FF201C    
VAR_VDP_BUSY      equ $FF201E  
VAR_SEEK_IS_TAP   equ $FF201F    
VAR_UI_FLAG       equ $FF2020    ; bit0=更新时间, bit1=读取手柄

VAR_PLAY_MODE     equ $FF2022    
VAR_PLAY_INDEX    equ $FF2024    
VAR_RNG_SEED      equ $FF2026    
VAR_CUR_REGION    equ $FF202E 
VAR_SYS_TIMER     equ $FF2030    
VAR_SYS_SHOW      equ $FF2032 
VAR_B_HOLD_TIMER  equ $FF2034 
VAR_LIST_DIRTY    equ $FF203A   
VAR_TIME_STR      equ $FF2110
VAR_PLAYLIST      equ $FF2300

; ====================================================
; 核心消费宏：雷打不动的 30 周期 (绝对不可修改)
; ====================================================
PLAY_SAMPLE_CORE MACRO
    move.b  (a5, d6.w), (a4)    
    addq.w  #1, d6              
    andi.w  #RING_BUF_MASK, d6  
    ENDM                            

; ====================================================
; 全局播放速度控制 (节拍器)
; ====================================================
PITCH_DELAY MACRO
    move.w  #0, d1     
.\@_delay:
    nop                 
    dbra    d1, .\@_delay
    ENDM
	
; ====================================================
; 向量表 (彻底废弃 VInt)
; ====================================================
    org $000000
    dc.l $00FFFE00          
    dc.l EntryPoint         
    dcb.l 28, DummyHandler  
    dc.l DummyHandler       
    dcb.l 33, DummyHandler  

; ====================================================
; ROM 头部信息
; ====================================================
    org $000100
    dc.b "SEGA MEGA DRIVE "                                 
    dc.b "KRIKZZ ED DEMO  "                                 
    dc.b "PURE 68000 JIT ENGINE                           " 
    dc.b "PURE 68000 JIT ENGINE                           " 
    dc.b "GM 00000000-00"                                   
    dc.w $0000                                              
    dc.b "J               "                                 
    dc.l $00000000, $003FFFFF   
    dc.l $00FF0000, $00FFFFFF                               
    dc.b "            "                                     
    dc.b "                                                    " 
    dc.b "JUE             "                                 
    
    org $000200

EntryPoint:
    move.w  #$2700, sr        

    move.b  $A10001, d0
    andi.b  #$0F, d0
    beq.s   .SkipTMSS
    move.l  #'SEGA', $A14000
.SkipTMSS:

    ; =========================================
    ; 🟢 修复 1：Z80 防死锁接管标准流程
    ; =========================================
    move.w  #$0100, $A11200   ; 1. 先强制唤醒 Z80 (释放复位)
    nop
    move.w  #$0100, $A11100   ; 2. 再向清醒的 Z80 申请总线
.wait_z80_init:
    move.w  $A11100, d0
    btst    #8, d0
    bne.s   .wait_z80_init    ; 此时 Z80 是醒着的，瞬间放行，绝不死锁
    move.w  #$0000, $A11200   ; 3. 拿到总线后重新摁死复位
    ; =========================================

    move.b  #$40, $A10009     
    move.b  #1, $A130F1       
    move.w  #4096, d1        
.flush_old_fifo:
    move.w  $A130D2, d0       
    andi.w  #$07FF, d0        
    beq.s   .fifo_ok          
    move.w  $A130D0, d0       
    dbra    d1, .flush_old_fifo
.fifo_ok:

    tst.w   $C00004           
    lea     $FF0000, a0       
    move.w  #$3FFF, d0        
    moveq   #0, d1
.clr_ram_init:
    move.l  d1, (a0)+
    dbra    d0, .clr_ram_init

    move.b  #$B6, $A04002     
    nop
    nop
    move.b  #$C0, $A04003     
    nop
    nop
    move.b  #$2B, $A04000     
    nop
    nop
    move.b  #$80, $A04001     
    nop
    nop
    move.b  #$2A, $A04000     

    ; ★ 新增：开机提前绑定核心指针并清空音频环形缓冲区，防止首次打开文件时乱写或爆音
    lea     $A04001, a4         
    lea     RING_BUF_BASE, a5   
    lea     $A10003, a3         
    bsr.w   Util_SilenceAudioBuf

    bsr.w   UI_Init
    
    clr.b   VAR_JOY_STATE
    clr.b   VAR_JOY_EDGE
    clr.w   VAR_TRACK_REQ
    clr.b   VAR_REPEAT_BTN      
    clr.w   VAR_REPEAT_TIMER  
    clr.b   VAR_VDP_BUSY
    clr.w   VAR_SYS_TIMER        
    clr.b   VAR_SYS_SHOW         
    clr.w   VAR_B_HOLD_TIMER     
    clr.b   VAR_UI_FLAG
    move.w  #$FFFF, VAR_LAST_SEC
    move.w  #4, VAR_PLAY_STATE

    bsr.w   Util_InitPlaylist
    bsr.w   UI_ShowMode          
    
    move.b  $A10001, d0
    btst    #6, d0              
    beq.s   .boot_is_ntsc
    move.b  #$FF, VAR_CUR_REGION 
    bra.s   .boot_rgn_done
.boot_is_ntsc:
    move.b  #0, VAR_CUR_REGION  
.boot_rgn_done:

    move.w  #4, VAR_PLAY_STATE  
    bsr.w   UI_ShowState        
    bsr.w   UI_ShowTrack
    clr.w   VAR_PLAY_SEC
    move.w  VAR_PLAY_SEC, VAR_LAST_SEC
    bsr.w   UI_ShowTime

.boot_standby_loop:
    bsr.w   Util_ReadJoy_Idle   
    
    btst    #6, d1              
    bne.w   PlayCurrentTrack    
    btst    #0, d1              
    bne.w   .boot_prev
    btst    #1, d1              
    bne.s   .boot_next
    
    btst    #5, d1              
    beq.s   .boot_skip_mode     
    bsr.w   Util_ChangeMode     
.boot_skip_mode:
    
    move.w  #9000, d1           
.bs_del: nop
    dbra    d1, .bs_del
    bra.w   .boot_standby_loop

.boot_prev:
    bsr.w   Util_PrevTrack_Manual
    bsr.w   UI_ShowTrack
    bsr.w   UI_ShowTime
    bra.w   .boot_standby_loop
    
.boot_next:
    bsr.w   Util_NextTrack_Manual
    bsr.w   UI_ShowTrack
    bsr.w   UI_ShowTime
    bra.w   .boot_standby_loop

; ====================================================
; 播放初始化
; ====================================================
Start_Pure_Audio:
    move.w  #1, VAR_PLAY_STATE
    bsr.w   UI_ShowState        

    lea     $A04001, a4         
    lea     RING_BUF_BASE, a5   
    lea     $A10003, a3         

    move.w  #$0100, $A11100     
    move.w  #$0100, $A11200     
.wait_z80_bus:
    btst    #0, $A11100         
    bne.s   .wait_z80_bus       

    move.b  #$B6, $A04002       
    nop
    nop
    move.b  #$C0, $A04003       
    nop
    nop
    move.b  #$2B, $A04000       
    nop
    nop
	move.b  #$80, $A04001       
    nop
    nop
    move.b  #$2A, $A04000       

    ; 彻底清理残余缓冲区，防止起步瞬间读取到上首歌的垃圾数据
    bsr.w   Util_SilenceAudioBuf

    ; ★ 新增：起步预读第 1 个 1024 字节块到缓冲区头部 (0..1023)
    ; 预读期间将 d6 放在 2048 ($0800) 静音区空转，彻底防止吞字头与秒表偷跑
    move.w  #$0800, d6          
    lea     (a5), a1            
    move.l  #1024, d2           
    bsr.w   ED_FileRead         

    move.w  #1024, d7           ; 写指针推进到 1024
    moveq   #0, d6              ; 读指针精准归零，从第 0 字节开始播放
    move.w  #SEC_TICK_MAX, d5   ; 满额启动第 1 秒倒计时
    move.w  #1, d4              ; 首拍后立即触发 60Hz 检查以继续补满剩余缓冲
    clr.b   VAR_UI_FLAG         
    
    bra.w   Return_To_Audio_Loop

; ====================================================
; ★ 全局热切换路由分发器 (所有杂务结束后的唯一回归点)
; ====================================================
Return_To_Audio_Loop:
    move.b  $A10001, d0         ; [实时摸底] 获取底层引脚电平
    btst    #6, d0              ; [校验制式] 0=NTSC, 1=PAL
    bne.s   Main_Audio_Loop_PAL ; 拨动到 PAL，导向 PAL 车道
    bra.w   Main_Audio_Loop_NTSC; 拨动到 NTSC，导向 NTSC 车道

; ====================================================
; 核心绞肉机主循环 - NTSC 车道 (基准 156 周期 + 7/32 分频抽拍补偿)
; ====================================================
Main_Audio_Loop_NTSC:
    PLAY_SAMPLE_CORE            ; [30周期]
    
    subq.w  #1, d5              ; [4周期]
    beq.w   Inline_Tick_NTSC    ; [12周期(未跳)]
    
.skip_sec_ntsc:
    subq.w  #1, d4              ; [4周期]
    beq.s   .do_60hz_trampoline_ntsc ; [8周期(未跳)]

.fast_path_ntsc:
    move.w  d6, d1              ; [4周期] 借用连续递增的 d6 做 7/64 均匀分频
    andi.w  #63, d1             ; [8周期] ★ 改为 MOD 64 (0..63)，抽拍率折半为 7/64
    subq.w  #7, d1              ; [4周期] 当 d1 为 0..6 (7/64 概率) 时借位 C=1
    bcs.s   .fast_ntsc_skip     ; [8周期(未跳) / 10周期(跳，省2周期)]
    nop                         ; [4周期(未跳时执行)]
.fast_ntsc_skip:
    moveq   #3, d1              ; [4周期]
.delay_ntsc:
    dbra    d1, .delay_ntsc     ; [44周期]
    nop                         ; [4周期]
    nop                         ; [4周期]
    bra.s   Main_Audio_Loop_NTSC; [10周期] (未跳共94周期，跳共92周期)

.do_60hz_trampoline_ntsc:
    bra.w   Action_60Hz_Tasks

; ====================================================
; ★ 核心绞肉机主循环 - PAL 车道 (基准 154 周期 + 5/32 分频拉平补偿)
; ====================================================
Main_Audio_Loop_PAL:
    PLAY_SAMPLE_CORE            ; [30周期]
    
    subq.w  #1, d5              ; [4周期]
    beq.w   Inline_Tick_PAL     ; [12周期(未跳)]
    
.skip_sec_pal:
    subq.w  #1, d4              ; [4周期]
    beq.s   .do_60hz_trampoline_pal ; [8周期(未跳)] 

.fast_path_pal:
    move.w  d6, d1              ; [4周期] 借用连续递增的 d6 做 7/64 均匀分频
    andi.w  #63, d1             ; [8周期] ★ 改为 MOD 64 (0..63)，步进精度 1.19Hz
    subq.w  #7, d1              ; [4周期] ★ 7/64 概率补 2 周期，锁定 ~2999.37Hz / ~440.0Hz
    bcc.s   .fast_pal_skip      ; [8周期(未跳) / 10周期(跳)]
    nop                         ; [4周期(未跳时执行)]
.fast_pal_skip:
    moveq   #3, d1              ; [4周期]
.delay_pal:
    dbra    d1, .delay_pal      ; [44周期]
    nop                         ; [4周期]
    nop                         ; [4周期]
    bra.s   Main_Audio_Loop_PAL ; [10周期] (跳共92周期=154c，未跳共94周期=156c)

.do_60hz_trampoline_pal:
    bra.w   Action_60Hz_Tasks

; ====================================================
; ★ 60Hz 杂务处理块 (严格 3x156 周期定宽流水线，0 颤音版)
; ====================================================
Action_60Hz_Tasks:
    move.w  #JOY_TICK_MAX, d4   ; [8]
    
    move.w  d7, d0              ; [4]
    sub.w   d6, d0              ; [4]
    andi.w  #RING_BUF_MASK, d0  ; [8]
    cmp.w   #3072, d0           ; [8]
    bcs.w   Action_Refill_FIFO  ; [12 未跳 / 10 跳]

    ; --- 槽位 1：拉高 TH + 读取随机数种子 (凑齐 156 周期) ---
    move.b  #$40, (a3)          ; [12] 拉高 TH
    move.w  $C00008, d0         ; [16] 趁多路器电平稳定间隙抓取 HV 计数器
    nop                         ; [4]
    move.b  (a3), d3            ; [8]  读取第一阶段按键
    
    PLAY_SAMPLE_CORE            ; [30] ★【杂务 DAC 1】(距主循环上次喂食恰好 156 周期)
    
    ; --- 槽位 2：拉低 TH + 扰动种子 + 合成按键状态 (凑齐 156 周期) ---
    move.b  #$00, (a3)          ; [12] 拉低 TH
    eor.w   d0, VAR_RNG_SEED+2  ; [20] 趁多路器电平稳定间隙更新随机种子
    move.b  (a3), d2            ; [8]  读取第二阶段按键
    
    move.b  d2, d0              ; [4]
    lsl.b   #2, d0              ; [10]
    andi.b  #$C0, d0            ; [8]
    move.b  d3, d1              ; [4]
    andi.b  #$3F, d1            ; [8]
    or.b    d1, d0              ; [4]
    not.b   d0                  ; [4]
    
    move.b  VAR_JOY_STATE, d1   ; [16]
    move.b  d0, VAR_JOY_STATE   ; [16]
    eor.b   d0, d1              ; [4]
    and.b   d0, d1              ; [4]
    nop                         ; [4]
    
    PLAY_SAMPLE_CORE            ; [30] ★【杂务 DAC 2】(距 DAC 1 恰好 156 周期)

    ; --- 槽位 3：连发计时与 B 键长按检测 (凑齐 154 周期) ---
    clr.b   $FF2021             ; [16]
    move.b  d0, d2              ; [4]
    andi.b  #$0F, d2            ; [8]
    beq.s   .clear_repeat       ; [10 跳 / 8 未跳]

    move.b  d1, d3              ; [4]
    andi.b  #$0F, d3            ; [8]
    bne.s   .first_press        ; [10 跳 / 8 未跳]

    subq.w  #1, VAR_REPEAT_TIMER; [16]
    bgt.s   .done_repeat        ; [10 跳 / 8 未跳]
    
    move.w  #6, VAR_REPEAT_TIMER; [16]
    or.b    d2, d1              ; [4]
    move.b  #1, $FF2021         ; [16]
    bra.s   .done_repeat        ; [10]

.first_press:
    move.w  #30, VAR_REPEAT_TIMER
    bra.s   .done_repeat

.clear_repeat:
    clr.w   VAR_REPEAT_TIMER    ; [16] 直接自然落入下一行，无需跳转[cite: 1]

.done_repeat:
    move.b  d1, VAR_JOY_EDGE    ; [16]
    beq.s   .no_btn             ; [10 跳]
    bset    #1, VAR_UI_FLAG     ; [16]
.no_btn:
    btst    #4, d0              ; [10] 检测 B 键是否按住
    bne.s   .b_hold_in          ; [8 未跳]
    clr.w   VAR_B_HOLD_TIMER    ; [16]
    bra.s   .b_hold_done        ; [10]
.b_hold_in:
    addq.w  #1, VAR_B_HOLD_TIMER
.b_hold_done:
    PLAY_SAMPLE_CORE            ; [30] ★【杂务 DAC 3】(距 DAC 2 约 154 周期)

    ; --- 槽位 4：制式热切换校验 + 扣除秒计数返回主循环 (凑齐 156 周期) ---
    btst    #6, $A10001         ; [20]
    sne     d2                  ; [6]  NTSC=$00, PAL=$FF
    cmp.b   VAR_CUR_REGION, d2  ; [16]
    bne.s   .rgn_changed_in     ; [8 未跳]
    cmp.w   #60, VAR_B_HOLD_TIMER ; [16]
    beq.s   .b_trig_in          ; [8 未跳]

.sys_in_done:
    tst.b   VAR_UI_FLAG         ; [16]
    bne.w   Action_Handle_Flags ; [12 未跳]
    
    subq.w  #3, d5              ; [4]  扣除本轮杂务消耗的 3 个样本
    bls.s   .sec_ovf_tasks      ; [8 未跳]
    
    tst.b   d2                  ; [4]
    bne.w   Main_Audio_Loop_PAL ; [12 未跳 / 10 跳]
    nop                         ; [4]  ★ NTSC 60Hz 出口微调垫片 (配合主循环锁定 3000.0Hz)
    bra.w   Main_Audio_Loop_NTSC; [12]

.rgn_changed_in:
    move.b  d2, VAR_CUR_REGION
    tst.b   VAR_SYS_SHOW
    beq.s   .sys_in_done
    bsr.w   UI_ShowSysRegion
    bra.s   .sys_in_done

.b_trig_in:
    eori.b  #1, VAR_SYS_SHOW
    bsr.w   UI_ShowSysRegion
    bra.s   .sys_in_done

.sec_ovf_tasks:
    PLAY_SAMPLE_CORE            ; [30] ★ 准时补喂本拍 DAC (衔接主循环头部节拍)
    subq.w  #1, d5              ; [4]  扣除本拍消耗的 1 个样本 (保留负数余量)
    tst.b   d2                  ; [4]  直接跳入对应制式的秒表刷新引擎，绝不吞秒！
    bne.w   Inline_Tick_PAL     ; [10 跳]
    bra.w   Inline_Tick_NTSC    ; [12]

; ====================================================
; ★ 极简进货 (带退场补喂 DAC 与跨秒无缝跳字修复)
; ====================================================
Action_Refill_FIFO:
    move.w  d6, -(sp)           ; [8]
    lea     (a5, d7.w), a1      ; [12]
    move.l  #1024, d2           ; [12]
    bsr.w   ED_FileRead         ; [18]
    
    add.w   #1024, d7           ; [8]
    andi.w  #RING_BUF_MASK, d7  ; [8]

    move.w  (sp)+, d0           ; [8]
    move.w  d6, d1              ; [4]
    sub.w   d0, d1              ; [4]
    andi.w  #RING_BUF_MASK, d1  ; [8]

    sub.w   d1, d5              ; [4]
    bls.s   .sec_overflow       ; [8 未跳]
    
    bra.w   Return_To_Audio_Loop; [12]

.sec_overflow:
    PLAY_SAMPLE_CORE            ; [30] ★ 准时补喂退场后的第一拍 DAC
    subq.w  #1, d5              ; [4]  扣除本拍消耗的 1 个样本 (保留负数余量)
    btst    #6, $A10001         ; [20] 检测当前制式
    bne.w   Inline_Tick_PAL     ; [10 跳] 直接进入秒表刷新引擎！
    bra.w   Inline_Tick_NTSC    ; [12]

; ====================================================
; 杂项委派区 
; ====================================================
Action_Handle_Flags:
    btst    #1, VAR_UI_FLAG
    beq.w   .chk_time
    
    bclr    #1, VAR_UI_FLAG
    move.b  VAR_JOY_EDGE, d0
    
    btst    #0, d0              
    bne.w   .do_prev
    btst    #1, d0              
    bne.w   .do_next
    btst    #2, d0              
    bne.w   .do_rew
    btst    #3, d0              
    bne.w   .do_ff
    btst    #4, d0              
    bne.w   .do_stop
    btst    #5, d0              
    bne.w   .do_mode
    btst    #6, d0              
    bne.w   .do_pause
    
    bra.w   Return_To_Audio_Loop     

.do_prev:
    bsr.w   Util_PrevTrack_Manual
    bra.s   .apply_track_switch

.do_next:
    bsr.w   Util_NextTrack_Manual

.apply_track_switch:
    move.w  VAR_PLAY_STATE, d0
    cmp.w   #1, d0
    bne.w   .to_stop            
    
    tst.b   $FF2021             
    bne.w   .track_scrub_start  
    
    bra.w   PlayCurrentTrack    
    
.to_stop:
    bsr.w   UI_ShowTrack        
    bra.w   .do_stop

.track_scrub_start:
    bsr.w   UI_ShowTrack        
    
.track_scrub_wait:
    move.w  #6, d4              
.ts_wait_frame:
    move.w  #9000, d1           
.ts_del: nop
    dbra    d1, .ts_del
    
    move.b  #$40, $A10003
    nop; nop
    move.b  $A10003, d3
    move.b  #$00, $A10003
    nop; nop
    move.b  $A10003, d2
    move.b  d2, d0
    lsl.b   #2, d0
    andi.b  #$C0, d0
    move.b  d3, d1
    andi.b  #$3F, d1
    or.b    d1, d0
    not.b   d0
    
    move.b  d0, d2
    andi.b  #$03, d2            
    beq.w   .track_scrub_commit 
    
    subq.w  #1, d4
    bgt.s   .ts_wait_frame      
    
    btst    #1, d0              
    bne.s   .ts_next            
.ts_prev:
    bsr.w   Util_PrevTrack_Manual
    bra.s   .track_scrub_start
.ts_next:
    bsr.w   Util_NextTrack_Manual
    bra.s   .track_scrub_start

.track_scrub_commit:
    move.b  d0, VAR_JOY_STATE   
    bra.w   PlayCurrentTrack    

.do_mode:
    bsr.w   Util_ChangeMode
    PLAY_SAMPLE_CORE            ; ★ 补喂一次 DAC 并扣除杂务消耗的样本数
    subq.w  #4, d5
    bra.w   Return_To_Audio_Loop     

.do_ff:
    move.w  VAR_CUR_TRACK, $FF202A  
    move.b  #1, $FF202C             
    bra.s   .ff_rew_start

.do_rew:
    move.w  VAR_CUR_TRACK, $FF202A  
    move.b  #0, $FF202C             

.ff_rew_start:
    bsr.w   .Apply_Step
    bsr.w   UI_ShowTime         
    
    move.w  #30, d4
.deadzone_wait:
    bsr.w   .Wait_One_Frame_And_ReadJoy
    move.b  d0, d2
    andi.b  #$0C, d2            
    beq.w   .scrub_commit       
    
    subq.w  #1, d4
    bgt.s   .deadzone_wait      
    
.continuous_scrub:
    move.w  #6, d4              
.scrub_wait:
    bsr.w   .Wait_One_Frame_And_ReadJoy
    move.b  d0, d2
    andi.b  #$0C, d2
    beq.w   .scrub_commit       
    
    subq.w  #1, d4
    bgt.s   .scrub_wait
    
    move.b  d0, d2
    andi.b  #$08, d2            
    bne.s   .keep_ff
    move.b  #0, $FF202C         
    bra.s   .do_step
.keep_ff:
    move.b  #1, $FF202C         
.do_step:
    bsr.w   .Apply_Step         
    bsr.w   UI_ShowTime
    bra.s   .continuous_scrub

.Apply_Step:
    move.w  VAR_PLAY_SEC, d1
    tst.b   $FF202C             
    beq.w   .Apply_Rew

.Apply_FF:
    addq.w  #5, d1              
.ff_digest_loop:
    bsr.w   .Get_Cur_Track_Len  
    cmp.w   d2, d1
    blt.w   .save_sec           

    move.w  VAR_PLAY_MODE, d3
    cmp.w   #3, d3              
    beq.s   .ff_single_loop     
    cmp.w   #2, d3              
    beq.s   .ff_hit_bottom

    ; ★ 修复：如果是顺序播放 (MODE_NORM=0)，在切歌前先判断是否已处于最后一首
    ; 既避免污染专用寄存器 d5，又防止最后一首快进停止时内部曲目被篡改为第 1 首
    cmp.w   #0, d3              
    bne.s   .ff_do_next         
    move.w  VAR_PLAY_INDEX, d0
    addq.w  #1, d0
    cmp.w   #TOTAL_TRACKS, d0
    bge.s   .ff_hit_bottom      

.ff_do_next:
    movem.l d1/d2, -(sp)        
    bsr.w   Util_NextTrack_Manual
    movem.l (sp)+, d1/d2

.ff_cross_ok:
    sub.w   d2, d1              
    bsr.w   UI_ShowTrack        
    bra.s   .ff_digest_loop     

.ff_single_loop:
    sub.w   d2, d1              
    bra.s   .ff_digest_loop     

.ff_hit_bottom:
    addq.l  #4, sp              
    bra.w   .do_stop

.Apply_Rew:
    subq.w  #5, d1              
.rew_digest_loop:
    tst.w   d1
    bpl.w   .save_sec           

    move.w  VAR_PLAY_MODE, d3
    cmp.w   #3, d3              
    beq.s   .rew_single_loop    
    cmp.w   #2, d3              
    beq.s   .rew_hit_bottom     

    cmp.w   #0, d3              
    bne.s   .rew_cross_ok       
    
    tst.w   VAR_PLAY_INDEX
    beq.s   .rew_hit_bottom     

.rew_cross_ok:
    movem.l d1, -(sp)           
    bsr.w   Util_PrevTrack_Manual
    movem.l (sp)+, d1
    
    bsr.w   UI_ShowTrack        
    bsr.w   .Get_Cur_Track_Len  
    add.w   d2, d1              
    bra.s   .rew_digest_loop    

.rew_single_loop:
    bsr.w   .Get_Cur_Track_Len
    add.w   d2, d1              
    bra.s   .rew_digest_loop

.rew_hit_bottom:
    moveq   #0, d1              

.save_sec:
    move.w  d1, VAR_PLAY_SEC
    move.w  d1, VAR_LAST_SEC    
    rts

.Get_Cur_Track_Len:
    moveq   #0, d2
    move.w  VAR_CUR_TRACK, d2
    subq.w  #1, d2
    add.w   d2, d2
    lea     TrackTimes(pc), a0
    move.w  (a0, d2.w), d2
    rts

.Wait_One_Frame_And_ReadJoy:
    move.w  #9000, d1           
.wait_loop: nop
    dbra    d1, .wait_loop
    
    move.b  #$40, $A10003
    nop; nop
    move.b  $A10003, d3
    move.b  #$00, $A10003
    nop; nop
    move.b  $A10003, d2
    
    move.b  d2, d0
    lsl.b   #2, d0
    andi.b  #$C0, d0
    move.b  d3, d1
    andi.b  #$3F, d1
    or.b    d1, d0
    not.b   d0                  
    rts

.scrub_commit:
    move.b  d0, VAR_JOY_STATE   
    bsr.w   Util_SilenceAudioBuf ; ★ 新增：在 Seek 或跨曲打开文件前先清空旧缓存残音
    
    move.w  VAR_CUR_TRACK, d0
    cmp.w   $FF202A, d0
    bne.s   .commit_cross       
    
    move.w  VAR_PLAY_SEC, d0
    mulu.w  #SEC_TICK_MAX, d0
    move.l  d0, VAR_FILE_POS    
    
    bsr.w   ED_SeekFile
    bra.w   Start_Pure_Audio    ; ★ 直接复用起步初始化，清空旧缓存残音并立即触发补货 

.commit_cross:
    bsr.w   ED_FileOpenDynamic  
    
    move.w  VAR_PLAY_SEC, d0
    mulu.w  #SEC_TICK_MAX, d0
    move.l  d0, VAR_FILE_POS    
    
    tst.l   VAR_FILE_POS
    beq.s   .skip_seek_c        
    bsr.w   ED_SeekFile         
.skip_seek_c:
    bra.w   Start_Pure_Audio    

; ----------------------------------------------------
; 暂停状态机
; ----------------------------------------------------
.do_pause:
    move.w  #2, VAR_PLAY_STATE  
    bsr.w   UI_ShowState
.pause_wait:
    bsr.w   Util_ReadJoy_Idle   
    
    btst    #6, d1              
    bne.s   .resume_play
    btst    #4, d1              
    bne.s   .do_stop
    btst    #0, d1              
    bne.w   .do_prev
    btst    #1, d1              
    bne.w   .do_next
    
    btst    #5, d1              
    beq.s   .pause_skip_mode
    bsr.w   Util_ChangeMode
.pause_skip_mode:
    
    move.w  #9000, d1           
.p_del: nop
    dbra    d1, .p_del
    bra.w   .pause_wait
    
.resume_play:
    move.w  #1, VAR_PLAY_STATE  
    bsr.w   UI_ShowState
    bra.w   Return_To_Audio_Loop     

; ----------------------------------------------------
; 停止状态机
; ----------------------------------------------------
.do_stop:
    bsr.w   Util_SilenceAudioBuf ; ★ 新增：进入停止状态立即归中 DAC 并抹除残余音频
    move.w  #4, VAR_PLAY_STATE  
    bsr.w   UI_ShowState
    clr.w   VAR_PLAY_SEC
    move.w  VAR_PLAY_SEC, VAR_LAST_SEC
    bsr.w   UI_ShowTime
.stop_wait:
    bsr.w   Util_ReadJoy_Idle   
    
    btst    #6, d1              
    bne.w   .do_restart
    btst    #0, d1              
    bne.w   .do_prev
    btst    #1, d1              
    bne.w   .do_next
    
    btst    #5, d1              
    beq.s   .stop_skip_mode
    bsr.w   Util_ChangeMode
.stop_skip_mode:
    
    move.w  #9000, d1
.s_del: nop
    dbra    d1, .s_del
    bra.w   .stop_wait
    
.do_restart:
    bra.w   PlayCurrentTrack    

; ----------------------------------------------------
; 时间跳动结束 (EOF) 判定逻辑 (带 DAC 补喂)
; ----------------------------------------------------
.chk_time:
    btst    #0, VAR_UI_FLAG
    beq.w   Return_To_Audio_Loop     
    
    bclr    #0, VAR_UI_FLAG
    
    moveq   #0, d0
    move.w  VAR_CUR_TRACK, d0
    subq.w  #1, d0
    add.w   d0, d0
    lea     TrackTimes(pc), a0
    move.w  (a0, d0.w), d1
    cmp.w   VAR_PLAY_SEC, d1
    bcs.s   .is_eof_now         ; ★ 改为 bcs：让最后一秒完整显示并播完零头尾音后再切歌
    
    ; ★ 未到曲目结尾：补喂一次 DAC 消除检查耗时，再返回主循环
    PLAY_SAMPLE_CORE
    subq.w  #4, d5
    bra.w   Return_To_Audio_Loop

.is_eof_now:
    bsr.w   Util_HandleEOF
    tst.w   d0
    beq.w   PlayCurrentTrack    
    cmp.w   #2, d0
    beq.w   PlayCurrentTrack    
    bra.w   .do_stop  

; ====================================================
; 文件 I/O 加载引擎
; ====================================================
PlayCurrentTrack:
    bsr.w   Util_SilenceAudioBuf ; ★ 新增：在调用 ED_FileOpenDynamic 前彻底抹除上一首残音
    bsr.w   UI_ShowTrack
    clr.l   VAR_FILE_POS
    clr.w   VAR_PLAY_SEC
    clr.w   VAR_LAST_SEC         
    
    clr.w   $FF2036
    clr.w   $FF2038

    bsr.w   UI_ShowTime          
    bsr.w   ED_FileOpenDynamic  
    
    bra.w   Start_Pure_Audio

; ====================================================
; ★ 新增：音频环形缓冲区彻底静音清理子程序
; ====================================================
Util_SilenceAudioBuf:
    movem.l d0-d1/a1, -(sp)
    move.b  #$2A, $A04000
    nop
    nop
    move.b  #$80, $A04001       ; 立即将 YM2612 DAC 锁定为中心静音电平 $80
    move.w  #1023, d0           
    move.l  #$80808080, d1      
    lea     RING_BUF_BASE, a1   
.clr_buf_loop:
    move.l  d1, (a1)+
    dbra    d0, .clr_buf_loop
    movem.l (sp)+, d0-d1/a1
    rts

; ====================================================
; 闲置状态专用：带全向连发的手柄读取子程序
; ====================================================
Util_ReadJoy_Idle:
    move.w  $C00008, d0
    eor.w   d0, VAR_RNG_SEED+2

    move.b  #$40, $A10003
    nop
    nop
    move.b  $A10003, d3
    move.b  #$00, $A10003
    nop
    nop
    move.b  $A10003, d2
    
    move.b  d2, d0
    lsl.b   #2, d0
    andi.b  #$C0, d0
    move.b  d3, d1
    andi.b  #$3F, d1
    or.b    d1, d0
    not.b   d0
    
    move.b  VAR_JOY_STATE, d1
    move.b  d0, VAR_JOY_STATE
    eor.b   d0, d1
    and.b   d0, d1
    
    clr.b   $FF2021             
    
    move.b  VAR_JOY_STATE, d2
    andi.b  #$0F, d2            
    beq.s   .clr_rep
    
    move.b  d1, d3
    andi.b  #$0F, d3
    bne.s   .fst_prs
    
    subq.w  #1, VAR_REPEAT_TIMER
    bgt.s   .end_rep
    move.w  #6, VAR_REPEAT_TIMER 
    or.b    d2, d1               
    move.b  #1, $FF2021          
    bra.s   .end_rep
    
.fst_prs:
    move.w  #30, VAR_REPEAT_TIMER 
    bra.s   .end_rep
    
.clr_rep:
    clr.w   VAR_REPEAT_TIMER
    
.end_rep:
    move.b  d1, VAR_JOY_EDGE
    bsr.w   Util_UpdateSysRegion
    rts

; ====================================================
; 动态制式检测与长按 B 键显示切换 (供待机/暂停/停止态调用)
; ====================================================
Util_UpdateSysRegion:
    movem.l d0-d1, -(sp)        

    move.b  $A10001, d0         
    btst    #6, d0              
    beq.s   .upd_ntsc           
    move.b  #$FF, d1
    bra.s   .chk_rgn
.upd_ntsc:                      
    moveq   #0, d1
.chk_rgn:
    cmp.b   VAR_CUR_REGION, d1
    beq.s   .check_b_hold       
    
    move.b  d1, VAR_CUR_REGION  
    tst.b   VAR_SYS_SHOW        
    beq.s   .check_b_hold       
    bsr.w   UI_ShowSysRegion    

.check_b_hold:
    move.b  VAR_JOY_STATE, d0   
    btst    #4, d0              
    bne.s   .b_holding
    clr.w   VAR_B_HOLD_TIMER    
    bra.s   .done_sys
.b_holding:
    addq.w  #1, VAR_B_HOLD_TIMER
    cmp.w   #60, VAR_B_HOLD_TIMER 
    bne.s   .done_sys
    
    eori.b  #1, VAR_SYS_SHOW    
    bsr.w   UI_ShowSysRegion    

.done_sys:
    movem.l (sp)+, d0-d1        
    rts

; ==============================================================================
; ★ 终极内联展开秒表引擎 (NTSC / PAL 双修，消除尾部 290 周期缺口与连续 VDP 阻塞)
; ==============================================================================
Inline_Tick_NTSC:
    add.w   #SEC_TICK_MAX-15, d5 ; ★ 累加1秒周期并保留跨界余量
    addq.w  #1, VAR_PLAY_SEC    
    move.w  VAR_PLAY_SEC, VAR_LAST_SEC 

    ; ★ 利用原本 72 周期垫片窗口直接校验 EOF，播满最后一秒后立即切歌且绝不刷出 +1 秒画面
    move.w  VAR_CUR_TRACK, d1   
    add.w   d1, d1              
    lea     TrackTimes-2(pc), a0
    move.w  (a0, d1.w), d1      
    cmp.w   VAR_PLAY_SEC, d1    
    bcs.w   .is_eof_now         

    PLAY_SAMPLE_CORE            ; 【DAC 1】

    movem.l d0-d4/a0-a1, -(sp)
    
    move.w  $FF2038, d0         ; 取秒
    move.w  $FF2036, d1         ; 取分
    
    moveq   #1, d4              
.it_p2: dbra d4, .it_p2         
    nop                         
    PLAY_SAMPLE_CORE            ; 【DAC 2】

    addq.w  #1, d0              
    cmp.w   #60, d0             
    beq.s   .is_60_n            
.not_60_n:                      
    move.w  d1, d1              
    move.w  d1, d1              
    move.w  d1, d1              
    move.w  d1, d1              
    nop                         
    bra.s   .join_n             
.is_60_n:
    moveq   #0, d0              
    addq.w  #1, d1              
    cmp.w   #99, d1             
    bls.s   .join_n             
    move.w  #99, d1             
.join_n:
    move.w  d0, $FF2038         
    move.w  d1, $FF2036         

    moveq   #3, d4              
.it_p3: dbra d4, .it_p3         
    nop                         
    PLAY_SAMPLE_CORE            ; 【DAC 3】

    lea     LUT_Div10(pc), a0   
    lea     LUT_Mod10(pc), a1   
    
    moveq   #0, d2              
    move.b  (a0, d1.w), d2      ; 分十位
    moveq   #0, d4              
    move.b  (a1, d1.w), d4      ; 分个位
    
    moveq   #5, d3              
.it_p4: dbra d3, .it_p4         
    PLAY_SAMPLE_CORE            ; 【DAC 4】

    moveq   #0, d1              
    move.b  (a0, d0.w), d1      ; 秒十位
    moveq   #0, d3              
    move.b  (a1, d0.w), d3      ; 秒个位

    lsl.w   #1, d2              
    addi.w  #$0300, d2          
    lsl.w   #1, d4              
    addi.w  #$0300, d4          
    
    moveq   #4, d0              
.it_p5: dbra d0, .it_p5         
    PLAY_SAMPLE_CORE            ; 【DAC 5】

    lsl.w   #1, d1              
    addi.w  #$0300, d1          
    lsl.w   #1, d3              
    addi.w  #$0300, d3          
    
    move.l  #$47180003, VDP_CTRL ; ★ 提前设置上半行 VDP 地址，分散 FIFO 压力
    moveq   #5, d0              
.it_p6: dbra d0, .it_p6         
    nop
    PLAY_SAMPLE_CORE            ; 【DAC 6】

    move.w  d2, VDP_DATA        
    moveq   #7, d0              
.it_p7: dbra d0, .it_p7         
    PLAY_SAMPLE_CORE            ; 【DAC 7】
    
    move.w  d4, VDP_DATA        
    moveq   #7, d0              
.it_p8: dbra d0, .it_p8         
    PLAY_SAMPLE_CORE            ; 【DAC 8】
    
    move.w  #$0314, VDP_DATA    
    moveq   #7, d0              
.it_p9: dbra d0, .it_p9         
    PLAY_SAMPLE_CORE            ; 【DAC 9】
    
    move.w  d1, VDP_DATA        
    moveq   #7, d0              
.it_p10: dbra d0, .it_p10       
    PLAY_SAMPLE_CORE            ; 【DAC 10】
    
    move.w  d3, VDP_DATA        
    addq.w  #1, d2              
    addq.w  #1, d4              
    addq.w  #1, d1              
    addq.w  #1, d3              
    moveq   #5, d0              
.it_p10b: dbra d0, .it_p10b
    nop
    PLAY_SAMPLE_CORE            ; 【DAC 11】(将 VDP_CTRL 移到 DAC 11 之后，避免同槽位连写)

    move.l  #$47980003, VDP_CTRL 
    move.w  d2, VDP_DATA        
    moveq   #5, d0              
.it_p12: dbra d0, .it_p12       
    nop
    PLAY_SAMPLE_CORE            ; 【DAC 12】
    
    move.w  d4, VDP_DATA        
    moveq   #7, d0              
.it_p13: dbra d0, .it_p13       
    PLAY_SAMPLE_CORE            ; 【DAC 13】
    
    move.w  #$0315, VDP_DATA    
    moveq   #7, d0              
.it_p14: dbra d0, .it_p14       
    PLAY_SAMPLE_CORE            ; 【DAC 14】
    
    move.w  d1, VDP_DATA        
    moveq   #7, d0              
.it_p15: dbra d0, .it_p15       
    PLAY_SAMPLE_CORE            ; 【DAC 15】
    
    move.w  d3, VDP_DATA        ; [16]
    movem.l (sp)+, d0-d4/a0-a1  ; [68]
    
    moveq   #1, d0              ; [4]
.it_p16: dbra d0, .it_p16       ; [24]
    bra.w   Main_Audio_Loop_NTSC; [12] ★ 直接跳回主循环头部喂下一拍！(30+124=154周期)

; ================= PAL 独立恒定分支 =================
Inline_Tick_PAL:
    add.w   #SEC_TICK_MAX-15, d5 ; ★ 累加1秒周期并保留跨界余量
    addq.w  #1, VAR_PLAY_SEC    
    move.w  VAR_PLAY_SEC, VAR_LAST_SEC 

    ; ★ 利用原本 72 周期垫片窗口直接校验 EOF，播满最后一秒后立即切歌且绝不刷出 +1 秒画面
    move.w  VAR_CUR_TRACK, d1   
    add.w   d1, d1              
    lea     TrackTimes-2(pc), a0
    move.w  (a0, d1.w), d1      
    cmp.w   VAR_PLAY_SEC, d1    
    bcs.w   .is_eof_now         

    PLAY_SAMPLE_CORE            
    movem.l d0-d4/a0-a1, -(sp)  
    move.w  $FF2038, d0         
    move.w  $FF2036, d1         
    moveq   #1, d4              
.it_p2_p: dbra d4, .it_p2_p     
    nop                         
    PLAY_SAMPLE_CORE            
    addq.w  #1, d0              
    cmp.w   #60, d0             
    beq.s   .is_60_p            
.not_60_p:
    move.w  d1, d1              
    move.w  d1, d1              
    move.w  d1, d1              
    move.w  d1, d1              
    nop                         
    bra.s   .join_p             
.is_60_p:
    moveq   #0, d0              
    addq.w  #1, d1              
    cmp.w   #99, d1             
    bls.s   .join_p             
    move.w  #99, d1             
.join_p:
    move.w  d0, $FF2038         
    move.w  d1, $FF2036         
    moveq   #3, d4              
.it_p3_p: dbra d4, .it_p3_p     
    nop                         
    PLAY_SAMPLE_CORE            
    lea     LUT_Div10(pc), a0   
    lea     LUT_Mod10(pc), a1   
    moveq   #0, d2              
    move.b  (a0, d1.w), d2      
    moveq   #0, d4              
    move.b  (a1, d1.w), d4      
    moveq   #5, d3              
.it_p4_p: dbra d3, .it_p4_p     
    PLAY_SAMPLE_CORE            
    moveq   #0, d1              
    move.b  (a0, d0.w), d1      
    moveq   #0, d3              
    move.b  (a1, d0.w), d3      
    lsl.w   #1, d2              
    addi.w  #$0300, d2          
    lsl.w   #1, d4              
    addi.w  #$0300, d4          
    moveq   #4, d0              
.it_p5_p: dbra d0, .it_p5_p     
    PLAY_SAMPLE_CORE            
    lsl.w   #1, d1              
    addi.w  #$0300, d1          
    lsl.w   #1, d3              
    addi.w  #$0300, d3          
    move.l  #$47180003, VDP_CTRL 
    moveq   #5, d0              
.it_p6_p: dbra d0, .it_p6_p     
    nop
    PLAY_SAMPLE_CORE            
    move.w  d2, VDP_DATA        
    moveq   #7, d0              
.it_p7_p: dbra d0, .it_p7_p     
    PLAY_SAMPLE_CORE            
    move.w  d4, VDP_DATA        
    moveq   #7, d0              
.it_p8_p: dbra d0, .it_p8_p     
    PLAY_SAMPLE_CORE            
    move.w  #$0314, VDP_DATA    
    moveq   #7, d0              
.it_p9_p: dbra d0, .it_p9_p     
    PLAY_SAMPLE_CORE            
    move.w  d1, VDP_DATA        
    moveq   #7, d0              
.it_p10_p: dbra d0, .it_p10_p   
    PLAY_SAMPLE_CORE            
    move.w  d3, VDP_DATA        
    addq.w  #1, d2              
    addq.w  #1, d4              
    addq.w  #1, d1              
    addq.w  #1, d3              
    moveq   #5, d0              
.it_p10b_p: dbra d0, .it_p10b_p   
    nop
    PLAY_SAMPLE_CORE            
    move.l  #$47980003, VDP_CTRL 
    move.w  d2, VDP_DATA        
    moveq   #5, d0              
.it_p12_p: dbra d0, .it_p12_p   
    nop
    PLAY_SAMPLE_CORE            
    move.w  d4, VDP_DATA        
    moveq   #7, d0              
.it_p13_p: dbra d0, .it_p13_p   
    PLAY_SAMPLE_CORE            
    move.w  #$0315, VDP_DATA    
    moveq   #7, d0              
.it_p14_p: dbra d0, .it_p14_p   
    PLAY_SAMPLE_CORE            
    move.w  d1, VDP_DATA        
    moveq   #7, d0              
.it_p15_p: dbra d0, .it_p15_p   
    PLAY_SAMPLE_CORE            
    move.w  d3, VDP_DATA        
    movem.l (sp)+, d0-d4/a0-a1  
    moveq   #1, d0              
.it_p16_p: dbra d0, .it_p16_p   
    bra.w   Main_Audio_Loop_PAL ; ★ 直接跳回 PAL 主循环头部！

; === O(1) 静态查表字典 ===
LUT_Div10:
    dc.b 0,0,0,0,0,0,0,0,0,0, 1,1,1,1,1,1,1,1,1,1
    dc.b 2,2,2,2,2,2,2,2,2,2, 3,3,3,3,3,3,3,3,3,3
    dc.b 4,4,4,4,4,4,4,4,4,4, 5,5,5,5,5,5,5,5,5,5
    dc.b 6,6,6,6,6,6,6,6,6,6, 7,7,7,7,7,7,7,7,7,7
    dc.b 8,8,8,8,8,8,8,8,8,8, 9,9,9,9,9,9,9,9,9,9

LUT_Mod10:
    dc.b 0,1,2,3,4,5,6,7,8,9, 0,1,2,3,4,5,6,7,8,9
    dc.b 0,1,2,3,4,5,6,7,8,9, 0,1,2,3,4,5,6,7,8,9
    dc.b 0,1,2,3,4,5,6,7,8,9, 0,1,2,3,4,5,6,7,8,9
    dc.b 0,1,2,3,4,5,6,7,8,9, 0,1,2,3,4,5,6,7,8,9
    dc.b 0,1,2,3,4,5,6,7,8,9, 0,1,2,3,4,5,6,7,8,9
	
DummyHandler:
    rte

    include "ed_api.asm"
    include "utils.asm"          
    include "track_times.inc"    
    include "ui.asm"
    include "ui_data.inc"        
    even