; ==============================================================================
; ui.asm - MD 独立 UI 渲染模块 (无幽灵代码、极致精简版)
; ==============================================================================

VDP_CTRL        equ $C00004
VDP_DATA        equ $C00000
VAR_TRACK_STR   equ $FF2100     

; ==============================================================================
; 智能 DMA 推流子程序 (ROM -> VRAM $8000)
; 支持自动切割 128KB 硬件边界，彻底消除跨界花屏 Bug
; 传参: d1 = ROM 源地址, d2 = 传输长度(Word)
; ==============================================================================
Do_DMA_VRAM_8000:
    movem.l d0-d7, -(sp)         ; 保护所有用到的寄存器

    move.w  #$8174, VDP_CTRL     ; 保持屏幕亮起，开启 DMA
    move.w  #$8F02, VDP_CTRL     ; VRAM 增量为 2

    move.l  #$8000, d5           ; d5 = 初始目标 VRAM 地址
    andi.l  #$0000FFFF, d2       ; ★ 关键修复1：清除 d2 的高位垃圾，确保 32 位计算安全

.dma_loop:
    ; 计算当前地址到下一个 128KB 边界的距离
    move.l  d1, d0
    andi.l  #$0001FFFF, d0       ; 源地址在当前 128KB 块内的偏移
    move.l  #$00020000, d3
    sub.l   d0, d3               ; 到下一个边界的剩余字节数
    lsr.l   #1, d3               ; 换算为 Word 数

    cmp.l   d2, d3               ; ★ 关键修复2：改用 32 位比较 (cmp.l)，防止 $10000 被截断为 0
    bhs.s   .single_dma          ; 如果剩余容量 >= 待传容量，一波带走

    ; --- 核心防御：需要分割！本次只能传边界前的 d3 个 Word ---
    move.w  d3, d0               ; d0 = 本次传输 Word 数
    bsr.s   .exec_dma

    ; --- 准备下一次跨界传输 ---
    move.l  d3, d0               ; ★ 关键修复3：用 move.l 传递 d3，防止高位丢失
    add.l   d0, d0               ; d0 = 已传字节数
    add.l   d0, d1               ; ROM 源地址向后推移
    add.l   d0, d5               ; VRAM 目标地址同步推移
    sub.l   d3, d2               ; 扣除已传 Word 数
    bra.s   .dma_loop            ; 继续传输越界后的剩余部分

.single_dma:
    move.w  d2, d0               ; d0 = 本次传输 Word 数 (剩下的全部)
    bsr.s   .exec_dma

    movem.l (sp)+, d0-d7         ; 恢复寄存器
    rts

; ------------------------------------------------
; 内部执行单次 DMA (绝对不跨界)
; 传参: d1 = ROM 源地址, d0 = 传输长度(Word), d5 = 目标 VRAM 地址
; ------------------------------------------------
.exec_dma:
    ; 1. 设置传输长度
    move.w  d0, d7
    move.w  d7, d6
    andi.w  #$00FF, d6
    ori.w   #$9300, d6
    move.w  d6, VDP_CTRL
    lsr.w   #8, d7
    andi.w  #$00FF, d7
    ori.w   #$9400, d7
    move.w  d7, VDP_CTRL

    ; 2. 设置源地址
    move.l  d1, d7
    lsr.l   #1, d7
    move.w  d7, d6
    andi.w  #$00FF, d6
    ori.w   #$9500, d6
    move.w  d6, VDP_CTRL
    move.w  d7, d6
    lsr.w   #8, d6
    andi.w  #$00FF, d6
    ori.w   #$9600, d6
    move.w  d6, VDP_CTRL
    swap    d7
    andi.w  #$007F, d7
    ori.w   #$9700, d7
    move.w  d7, VDP_CTRL

    ; 3. 动态计算 VDP 目标命令并触发 (VRAM Write 对应 d5)
    ; 公式: $40000080 | ((Addr & $3FFF) << 16) | ((Addr & $C000) >> 14)
    move.l  d5, d6
    andi.l  #$3FFF, d6
    swap    d6
    move.l  d5, d7
    andi.l  #$C000, d7
    lsr.l   #8, d7
    lsr.l   #6, d7
    or.l    d7, d6
    ori.l   #$40000080, d6
    move.l  d6, VDP_CTRL         ; 射击！触发 DMA
    rts

; --------------------------------------------------------
; UI_Init (全静态 4BPP 极速加载)
; --------------------------------------------------------
UI_Init:
    movem.l d0-d7/a0-a1, -(sp)
    
    move.w  #$8134, VDP_CTRL     ; 关闭显示屏，防花屏
    move.w  #$8F02, VDP_CTRL     

    ; 0. 彻底清空 64KB VRAM
    move.l  #$40000000, VDP_CTRL
    move.w  #$7FFF, d0
    moveq   #0, d1
.clr_vram:
    move.w  d1, VDP_DATA
    dbra    d0, .clr_vram

    ; 1. 初始化调色板
    move.l  #$C0000000, VDP_CTRL
    move.w  #$0E82, VDP_DATA     ; 🚀 颜色 0: 背景色改为 SFC 天空蓝
    moveq   #14, d0
.pal_loop:
    move.w  #$0EEE, VDP_DATA     ; 颜色 1~15: 纯白 (保持字体为白色)
    dbra    d0, .pal_loop

    ; 2. 推送静态底图图块 -> VRAM $0000
    move.l  #$40000000, VDP_CTRL
    lea     UITiles, a0
    move.w  UITiles_Len, d7
    subq.w  #1, d7
.bg_tiles_loop:
    move.w  (a0)+, VDP_DATA
    dbra    d7, .bg_tiles_loop

    ; 3. 推送底图排版 -> Plane B ($E000)，带换行逻辑
    move.l  #$60000003, d3       
    lea     UIMap, a0
    moveq   #27, d1              
.bg_map_row:
    move.l  d3, VDP_CTRL         
    moveq   #39, d2              
.bg_map_col:
    move.w  (a0)+, VDP_DATA      
    dbra    d2, .bg_map_col
    add.l   #$00800000, d3       
    dbra    d1, .bg_map_row

    ; 4. 推送 0-9与符号 -> VRAM $6000
    move.l  #$60000001, VDP_CTRL 
    lea     UIDigits, a0
    move.w  UIDigits_Len, d7
    subq.w  #1, d7
.num_loop:
    move.w  (a0)+, VDP_DATA
    dbra    d7, .num_loop

    ; =========================================================
    ; ★ 新增 5. 推送所有状态文字 -> VRAM $9600 (一次性静态装填)
    ; $9600 完美避开曲名区的 $8000~$9500，再也不会被冲刷成白块
    ; =========================================================
    move.l  #$56000002, VDP_CTRL ; 指向 VRAM $9600
    lea     StateTiles, a0
    move.w  StateTiles_Len, d7
.state_loop:
    move.w  (a0)+, VDP_DATA
    dbra    d7, .state_loop

	; =========================================================
    ; ★ 修复点：推送所有播放模式文字 -> VRAM $9900 
    ; (如果没有这段，模式文字全是隐形的)
    ; =========================================================
    move.l  #$59000002, VDP_CTRL ; 指向 VRAM $9900
    lea     ModeTiles, a0
    move.w  ModeTiles_Len, d7
.mode_loop:
    move.w  (a0)+, VDP_DATA
    dbra    d7, .mode_loop

    ; =========================================================
    ; 推送制式状态文字 -> VRAM $A300
    ; 彻底避开前面的 UI，容量完全足够
    ; =========================================================
    move.l  #$63000002, VDP_CTRL
    lea     SysRegionTiles, a0
    move.w  SysRegionTiles_Len, d7
.sys_loop:
    move.w  (a0)+, VDP_DATA
    dbra    d7, .sys_loop

    move.w  #$8174, VDP_CTRL     ; 开启显示屏
    movem.l (sp)+, d0-d7/a0-a1
    rts

; --------------------------------------------------------
; UI_ShowMode (支持待机态与播放态 156 周期定宽无感刷新)
; --------------------------------------------------------
UI_ShowMode:
    cmp.w   #1, VAR_PLAY_STATE   ; 是否处于播放态？
    beq.s   UI_ShowMode_Play     ; 播放态走 156 周期定宽 DAC 喂食流水线

    move.w  sr, -(sp)            
    ori.w   #$0700, sr           
    move.b  #1, VAR_VDP_BUSY     
    move.w  (sp)+, sr            

    movem.l d0-d3, -(sp)

    move.w  VAR_PLAY_MODE, d0
    cmp.w   #4, d0
    ble.s   .calc_mode_tile
    moveq   #0, d0           

.calc_mode_tile:
    lsl.w   #4, d0               ; 偏移算法：16个图块 (x16)
    addi.w  #$04C8, d0           ; 基准图块号 $04C8 (对应 VRAM $9900)

    ; 坐标设定：Row 25 (Y=200), Col 8 (X=64) -> VDP 命令 $4C900003
    move.l  #$4C900003, d3
    moveq   #1, d1               ; 高度 2 行
.row_loop_mode:
    move.l  d3, VDP_CTRL         
    moveq   #7, d2               ; 宽度 8 列 (对应 4 个汉字 = 64 像素宽)
.col_loop_mode:
    move.w  d0, VDP_DATA         
    addq.w  #1, d0               
    dbra    d2, .col_loop_mode
    add.l   #$00800000, d3       
    dbra    d1, .row_loop_mode

    movem.l (sp)+, d0-d3
    clr.b   VAR_VDP_BUSY
    rts

; --------------------------------------------------------
; ★ 播放态专属：11 拍 × 156 周期定宽 VDP 写入流水线 (0 FIFO 阻塞)
; --------------------------------------------------------
UI_ShowMode_Play:
    ; --- 第 1 拍：计算图块号 + 设置上半行 VDP 地址 (凑齐 156 周期) ---
    PLAY_SAMPLE_CORE             ; [30] 【UI DAC 1】
    movem.l d0-d3, -(sp)         ; [40]
    move.w  VAR_PLAY_MODE, d0    ; [16]
    lsl.w   #4, d0               ; [14]
    addi.w  #$04C8, d0           ; [8]
    move.l  #$4C900003, VDP_CTRL ; [24] Row 25, Col 8
    moveq   #3, d2               ; [4]  4 组 × 2 列 = 8 列
    moveq   #0, d1               ; [4]
.mp_p1:
    dbra    d1, .mp_p1           ; [14]

    ; --- 第 2~5 拍：写入上半行 8 列 (每拍写 2 列，中间垫开 34 周期防 FIFO 满) ---
.mp_row1_loop:
    PLAY_SAMPLE_CORE             ; [30] 【UI DAC 2..5】
    move.w  d0, VDP_DATA         ; [16]
    addq.w  #1, d0               ; [4]
    moveq   #2, d1               ; [4]
.mp_r1a:
    dbra    d1, .mp_r1a          ; [34]
    move.w  d0, VDP_DATA         ; [16]
    addq.w  #1, d0               ; [4]
    moveq   #2, d1               ; [4]
.mp_r1b:
    dbra    d1, .mp_r1b          ; [34]
    dbra    d2, .mp_row1_loop    ; [10] (单轮严格 156 周期)

    ; --- 第 6 拍：设置下半行 VDP 地址 (凑齐 156 周期) ---
    PLAY_SAMPLE_CORE             ; [30] 【UI DAC 6】
    move.l  #$4D100003, VDP_CTRL ; [24] Row 26, Col 8 ($4C900003 + $00800000)
    moveq   #3, d2               ; [4]  4 组 × 2 列 = 8 列
    moveq   #8, d1               ; [4]
.mp_p6:
    dbra    d1, .mp_p6           ; [94]

    ; --- 第 7~10 拍：写入下半行 8 列 (每拍写 2 列，严格 156 周期) ---
.mp_row2_loop:
    PLAY_SAMPLE_CORE             ; [30] 【UI DAC 7..10】
    move.w  d0, VDP_DATA         ; [16]
    addq.w  #1, d0               ; [4]
    moveq   #2, d1               ; [4]
.mp_r2a:
    dbra    d1, .mp_r2a          ; [34]
    move.w  d0, VDP_DATA         ; [16]
    addq.w  #1, d0               ; [4]
    moveq   #2, d1               ; [4]
.mp_r2b:
    dbra    d1, .mp_r2b          ; [34]
    dbra    d2, .mp_row2_loop    ; [10]

    ; --- 第 11 拍：收尾补喂 DAC + 恢复寄存器退场 ---
    PLAY_SAMPLE_CORE             ; [30] 【UI DAC 11】
    movem.l (sp)+, d0-d3         ; [44]
    rts                          ; [16]
	
; --------------------------------------------------------
; UI_ShowState (基于 3 种真实状态的映射)
; --------------------------------------------------------
UI_ShowState:
    move.w  sr, -(sp)            ; 【新增】保存 SR
    ori.w   #$0700, sr           ; 【核心防御】临时闭锁中断
    move.b  #1, VAR_VDP_BUSY     ; 【安全立锁】置 Busy 标志
    move.w  (sp)+, sr            ; 【恢复中断】恢复 SR 状态

    movem.l d0-d3, -(sp)

    ; 根据 VAR_PLAY_STATE 映射到 0, 1, 2 的图块索引
    move.w  VAR_PLAY_STATE, d0
    
    cmp.w   #1, d0
    beq.s   .is_play
    
    cmp.w   #2, d0
    beq.s   .is_pause
    
    ; 如果是 3 (瞬时停止) 或 4 (待机) 或其他未知值，统一按“待机”处理
.is_idle:
    moveq   #2, d0           ; 索引 2 -> 待机
    bra.s   .calc_state_tile
    
.is_play:
    moveq   #0, d0           ; 索引 0 -> 播放
    bra.s   .calc_state_tile
    
.is_pause:
    moveq   #1, d0           ; 索引 1 -> 暂停

.calc_state_tile:            
    ; 计算基准 Tile 序号 (假设从 $9600 起始，即 $04B0)
    lsl.w   #3, d0           ; d0 = 状态索引 * 8
    addi.w  #$04B0, d0       

    ; 推送排版指针 -> Plane A (精准对齐“播放状态:”后面，彻底避开冒号)
    ; 坐标 Row 18, Col 33 -> 命令 $49420003
    move.l  #$49420003, d3       
    moveq   #1, d1           
.row_loop_state:
    move.l  d3, VDP_CTRL         
    moveq   #3, d2           
.col_loop_state:
    move.w  d0, VDP_DATA         
    addq.w  #1, d0               
    dbra    d2, .col_loop_state
    add.l   #$00800000, d3       
    dbra    d1, .row_loop_state

    movem.l (sp)+, d0-d3
    clr.b   VAR_VDP_BUSY
    rts

; --------------------------------------------------------
; UI_ShowTrack (DMA 中文曲名 + 编号显示)
; --------------------------------------------------------
UI_ShowTrack:
    move.w  sr, -(sp)            ; 【新增】将当前状态寄存器 SR 压栈保存
    ori.w   #$0700, sr           ; 【核心防御】切入最高中断级别 7，瞬间闭锁 VBlank 中断
    move.b  #1, VAR_VDP_BUSY     ; 【安全立锁】在绝对无中断干扰的环境下，安全立起 Busy 标志
    move.w  (sp)+, sr            ; 【恢复中断】恢复原 SR 状态，此时即使中断爆发，也会因 BUSY=1 自动跳过

    movem.l d0-d3/d7/a0, -(sp)
    
    ; 1. DMA 中文曲名推流
    moveq   #0, d0
    move.w  VAR_CUR_TRACK, d0
    subq.w  #1, d0
    move.w  d0, d1
    add.w   d1, d1
    add.w   d1, d0
    add.w   d0, d0
    lea     TrackTextDict(pc), a0
    move.l  (a0, d0.w), d1
    move.w  4(a0, d0.w), d2
    bsr.w   Do_DMA_VRAM_8000
    
    ; 2. 更新曲名排版 (贴合 Y=48 和 Y=80)
    move.l  #$43180003, d3       ; ★ 修正: Plane A, Row 6, Col 12
    move.w  #$0400, d0           
    moveq   #5, d1               ; ★ 从 3 改为 5 (现在是 6 行高度了)
.row_loop:
    move.l  d3, VDP_CTRL         
    moveq   #27, d2              
.col_loop:
    move.w  d0, VDP_DATA         
    addq.w  #1, d0               
    dbra    d2, .col_loop
    add.l   #$00800000, d3
    dbra    d1, .row_loop

    ; 3. 渲染曲目序号 (智能动态 2位/3位 切换)
    lea     VAR_TRACK_STR, a0
    move.w  #TOTAL_TRACKS, d7
    cmp.w   #99, d7
    bhi.s   .three_digits        ; 超过 99 首，跳转到 3 位数模式
    
.two_digits:
    move.w  VAR_CUR_TRACK, d0
    bsr.s   .conv_2              ; 转换 2 位数字
    move.b  #' ', (a0)+
    move.b  #'/', (a0)+
    move.b  #' ', (a0)+
    move.w  #TOTAL_TRACKS, d0
    bsr.s   .conv_2              ; 转换 2 位数字
    move.b  #0, (a0)+
    bra.s   .draw_num

.three_digits:
    move.w  VAR_CUR_TRACK, d0
    bsr.s   .conv_3              ; 转换 3 位数字
    move.b  #' ', (a0)+
    move.b  #'/', (a0)+
    move.b  #' ', (a0)+
    move.w  #TOTAL_TRACKS, d0
    bsr.s   .conv_3              ; 转换 3 位数字
    move.b  #0, (a0)+

.draw_num:
    move.l  #$49180003, d3       ; Plane A, Row 14, Col 12 (紧贴冒号)
    lea     VAR_TRACK_STR, a0
    bsr.w   UI_DrawString16x8

    movem.l (sp)+, d0-d3/d7/a0
    clr.b   VAR_VDP_BUSY
    rts

; ==================================
; 内部动态数字位转换子程序 (前置补0)
; ==================================
.conv_3:
    moveq   #0, d1
.div100:
    cmp.w   #100, d0
    blt.s   .done100
    sub.w   #100, d0
    addq.b  #1, d1
    bra.s   .div100
.done100:
    add.b   #'0', d1
    move.b  d1, (a0)+            ; 写入百位
    
    ; 注意：这里不要写 rts，巧妙地直接自然落入(Fallthrough)到下面的十位计算
.conv_2:
    moveq   #0, d1
.div10:
    cmp.w   #10, d0
    blt.s   .done10
    sub.w   #10, d0
    addq.b  #1, d1
    bra.s   .div10
.done10:
    add.b   #'0', d1
    add.b   #'0', d0
    move.b  d1, (a0)+            ; 写入十位
    move.b  d0, (a0)+            ; 写入个位
    rts

; --------------------------------------------------------
; UI_ShowTime (图块渲染版)
; --------------------------------------------------------
UI_ShowTime:
    move.b  #1, VAR_VDP_BUSY
    move.w  sr, -(sp)
    ori.w   #$0700, sr
    movem.l d0-d4/a0-a1, -(sp)
    
    lea     VAR_TIME_STR, a0

    move.b  #'0', 0(a0)
    move.b  #'0', 1(a0)
    move.b  #':', 2(a0)
    move.b  #'0', 3(a0)
    move.b  #'0', 4(a0)
    move.b  #' ', 5(a0)
    move.b  #'/', 6(a0)
    move.b  #' ', 7(a0)
    move.b  #'0', 8(a0)
    move.b  #'0', 9(a0)
    move.b  #':', 10(a0)
    move.b  #'0', 11(a0)
    move.b  #'0', 12(a0)
    move.b  #0,   13(a0)

    moveq   #0, d0
    move.w  VAR_LAST_SEC, d0
    moveq   #0, d1           
.cur_min_loop:
    cmp.w   #60, d0
    blt.s   .cur_min_done
    sub.w   #60, d0
    addq.w  #1, d1
    bra.s   .cur_min_loop
.cur_min_done:
    move.w  d1, $FF2036      ; ★ 新增：保存当前【分】供动态引擎使用
    move.w  d0, $FF2038      ; ★ 新增：保存当前【秒】供动态引擎使用
    move.w  d1, d2           
    moveq   #0, d3      
.cur_min_tens_loop:
    cmp.w   #10, d2
    blt.s   .cur_min_tens_done
    sub.w   #10, d2
    addq.b  #1, d3
    bra.s   .cur_min_tens_loop
.cur_min_tens_done:
    add.b   #'0', d3         
    add.b   #'0', d2         
    move.b  d3, 0(a0)        
    move.b  d2, 1(a0)        
    move.w  d0, d2           
    moveq   #0, d3           
.cur_sec_tens_loop:
    cmp.w   #10, d2
    blt.s   .cur_sec_tens_done
    sub.w   #10, d2
    addq.b  #1, d3
    bra.s   .cur_sec_tens_loop
.cur_sec_tens_done:
    add.b   #'0', d3         
    add.b   #'0', d2         
    move.b  d3, 3(a0)        
    move.b  d2, 4(a0)        

    moveq   #0, d0
    move.w  VAR_CUR_TRACK, d0
    subq.w  #1, d0           
    add.w   d0, d0           
    lea     TrackTimes(pc), a1   
    move.w  (a1, d0.w), d0   
    moveq   #0, d1           
.tot_min_loop:
    cmp.w   #60, d0
    blt.s   .tot_min_done
    sub.w   #60, d0
    addq.w  #1, d1
    bra.s   .tot_min_loop
.tot_min_done:
    move.w  d1, d2
    moveq   #0, d3
.tot_min_tens_loop:
    cmp.w   #10, d2
    blt.s   .tot_min_tens_done
    sub.w   #10, d2
    addq.b  #1, d3
    bra.s   .tot_min_tens_loop
.tot_min_tens_done:
    add.b   #'0', d3
    add.b   #'0', d2
    move.b  d3, 8(a0)
    move.b  d2, 9(a0)
    move.w  d0, d2
    moveq   #0, d3
.tot_sec_tens_loop:
    cmp.w   #10, d2
    blt.s   .tot_sec_tens_done
    sub.w   #10, d2
    addq.b  #1, d3
    bra.s   .tot_sec_tens_loop
.tot_sec_tens_done:
    add.b   #'0', d3
    add.b   #'0', d2
    move.b  d3, 11(a0)
    move.b  d2, 12(a0)

    move.l  #$47180003, d3       ; ★ 修正：Plane A, Row 18, Col 12 (紧贴冒号)
    bsr.w   UI_DrawString16x8

    movem.l (sp)+, d0-d4/a0-a1
    move.w  (sp)+, sr            
    clr.b   VAR_VDP_BUSY         
    rts

; --------------------------------------------------------
; UI_DrawString16x8: ASCII 转 16x8 图块渲染引擎
; --------------------------------------------------------
UI_DrawString16x8:
    movem.l d0-d5/a0-a1, -(sp)
    move.l  d3, VDP_CTRL
    move.l  a0, a1

.top_loop:
    moveq   #0, d2
    move.b  (a0)+, d2
    beq.s   .top_done
    bsr.s   .get_tile_idx
    add.w   #$0300, d2
    move.w  d2, VDP_DATA
    bra.s   .top_loop
.top_done:

    add.l   #$00800000, d3
    move.l  d3, VDP_CTRL
    move.l  a1, a0

.bot_loop:
    moveq   #0, d2
    move.b  (a0)+, d2
    beq.s   .bot_done
    bsr.s   .get_tile_idx
    add.w   #$0301, d2
    move.w  d2, VDP_DATA
    bra.s   .bot_loop
.bot_done:
    movem.l (sp)+, d0-d5/a0-a1
    rts

.get_tile_idx:
    cmp.b   #' ', d2
    beq.s   .is_space
    cmp.b   #'/', d2
    beq.s   .is_slash
    cmp.b   #':', d2
    beq.s   .is_colon
    sub.b   #'0', d2
    bra.s   .calc_tile
.is_space:
    moveq   #12, d2
    bra.s   .calc_tile
.is_slash:
    moveq   #11, d2
    bra.s   .calc_tile
.is_colon:
    moveq   #10, d2
.calc_tile:
    add.w   d2, d2
    rts
	
; --------------------------------------------------------
; UI_ShowSysRegion (动态显示/隐藏 8x8 制式信息) - 13字空间对齐版
; --------------------------------------------------------
UI_ShowSysRegion:
    move.w  sr, -(sp)
    ori.w   #$0700, sr
    move.b  #1, VAR_VDP_BUSY
    move.w  (sp)+, sr

    movem.l d0-d3, -(sp)

    tst.b   VAR_SYS_SHOW
    beq.s   .hide_sys

    ; === 显示状态 ===
    tst.b   VAR_CUR_REGION      
    bne.s   .is_pal             
    
.is_ntsc:
    move.w  #$0518, d0          ; NTSC 起始图块号
    bra.s   .draw_sys
    
.is_pal:
    move.w  #$0525, d0          ; ★ 修复：PAL起始图块号顺延 13 个位置 ($0518 + 13 = $0525)
    bra.s   .draw_sys

.hide_sys:
    ; === 隐藏状态 ===
    moveq   #0, d0              

.draw_sys:
    ; =================================================================
    ; ★ 坐标调整对齐区 (当前设定为 Row 27, Col 21)
    ; VDP 写命令公式: $40000003 + (Row * $80000) + (Col * $20000)
    ; 
    ; 原本 SYS 在 Col 25 ($4DB20003)。为了使 SYS 坐标绝对不变，
    ; 绘制起点必须向左偏移 4 个字符 (25 - 4 = 21)。
    ; Col 21 的 VDP 偏移为：21 * $20000 = $2A0000
    ; Row 27 的 VDP 偏移为：27 * $80000 = $D80000
    ; 最终地址：$40000003 + $D80000 + $2A0000 = $4DAA0003
    ; =================================================================
    move.l  #$4DAA0003, d3      ; Row 27, Col 21 (SYS 本体仍处于 Col 25)
    move.l  d3, VDP_CTRL         
    moveq   #12, d2             ; ★ 修复：循环 13 次 (画出 13 个 8x8 图块，dbra 使用 13-1=12)
    
.col_loop_sys:
    move.w  d0, VDP_DATA         
    tst.w   d0
    beq.s   .skip_inc           
    addq.w  #1, d0
.skip_inc:
    dbra    d2, .col_loop_sys

    movem.l (sp)+, d0-d3
    clr.b   VAR_VDP_BUSY
    rts
	
; ==============================================================================
; ★ UI_TickTime (100% 恒定周期 0 抖动秒表引擎)
; 彻底弃用 divu 硬件除法，全程采用 LUT 静态查表与精确 126 周期垫片
; ==============================================================================
UI_TickTime:
    move.w  sr, -(sp)
    ori.w   #$0700, sr
    move.b  #1, VAR_VDP_BUSY
    movem.l d0-d5/a0-a1, -(sp)

    ; 1. 恒定周期 BCD 进位推算
    move.w  $FF2038, d0        ; 取秒
    move.w  $FF2036, d1        ; 取分
    addq.w  #1, d0             
    cmp.w   #60, d0            
    bne.s   .sec_ok            
    moveq   #0, d0             
    addq.w  #1, d1             
    cmp.w   #99, d1            ; 防止超过 99 分钟导致查表越界
    bls.s   .sec_ok            
    move.w  #99, d1            
.sec_ok:
    move.w  d0, $FF2038        ; 存回秒
    move.w  d1, $FF2036        ; 存回分
    
    PLAY_SAMPLE_CORE           ; 【DAC 1】

    ; 2. O(1) 恒定周期查表，获取十位与个位 (不再产生寄存器污染)
    lea     LUT_Div10(pc), a0  
    lea     LUT_Mod10(pc), a1  
    
    moveq   #0, d2             
    move.b  (a0, d1.w), d2     ; M1 (分十位)
    moveq   #0, d4             
    move.b  (a1, d1.w), d4     ; M2 (分个位)
    
    moveq   #5, d5             
.w1: dbra   d5, .w1            ; 垫片填充 64 周期
    PLAY_SAMPLE_CORE           ; 【DAC 2】

    moveq   #0, d1             
    move.b  (a0, d0.w), d1     ; S1 (秒十位)
    moveq   #0, d3             
    move.b  (a1, d0.w), d3     ; S2 (秒个位)
    
    moveq   #7, d5             
.w2: dbra   d5, .w2            ; 垫片填充 84 周期
    PLAY_SAMPLE_CORE           ; 【DAC 3】

    ; 3. 转换为 VRAM 图块 ID
    lsl.w   #1, d2             
    addi.w  #$0300, d2         
    lsl.w   #1, d4             
    addi.w  #$0300, d4         
    lsl.w   #1, d1             
    addi.w  #$0300, d1         
    lsl.w   #1, d3             
    addi.w  #$0300, d3         
    
    moveq   #4, d5             
.w3: dbra   d5, .w3            ; 垫片填充 54 周期
    PLAY_SAMPLE_CORE           ; 【DAC 4】

    ; ==========================================================
    ; 4. VRAM 暴冲阶段 (严格锁定 126 周期指令耗时)
    ; ==========================================================
    ; --- 上半部分 (Row 18) ---
    move.l  #$47180003, VDP_CTRL  
    moveq   #9, d5                
.w4: dbra   d5, .w4               
    PLAY_SAMPLE_CORE           ; 【DAC 5】

    move.w  d2, VDP_DATA       ; 写入 M1 (分十位)
    moveq   #10, d5           
.pad1: dbra d5, .pad1          
    PLAY_SAMPLE_CORE           ; 【DAC 6】(8+4+114=126周期)

    move.w  d4, VDP_DATA       ; 写入 M2 (分个位)
    moveq   #10, d5           
.pad2: dbra d5, .pad2          
    PLAY_SAMPLE_CORE           ; 【DAC 7】(8+4+114=126周期)

    move.w  #$0314, VDP_DATA   ; 写入 冒号
    moveq   #9, d5            
.pad3: dbra d5, .pad3          
    nop                        
    PLAY_SAMPLE_CORE           ; 【DAC 8】(12+4+104+4=124周期)

    move.w  d1, VDP_DATA       ; 写入 S1 (秒十位)
    moveq   #10, d5           
.pad4: dbra d5, .pad4          
    PLAY_SAMPLE_CORE           ; 【DAC 9】(8+4+114=126周期)

    move.w  d3, VDP_DATA       ; 写入 S2 (秒个位)
    moveq   #10, d5           
.pad4b: dbra d5, .pad4b       
    PLAY_SAMPLE_CORE           ; 【DAC 10】

    ; --- 下半部分 (Row 19) ---
    move.l  #$47980003, VDP_CTRL  
    addq.w  #1, d2            
    addq.w  #1, d4            
    addq.w  #1, d1            
    addq.w  #1, d3            
    
    moveq   #8, d5            
.pad5_pre: dbra d5, .pad5_pre 
    PLAY_SAMPLE_CORE           ; 【DAC 11】

    move.w  d2, VDP_DATA       ; 写入 M1 底
    moveq   #10, d5           
.pad5: dbra d5, .pad5          
    PLAY_SAMPLE_CORE           ; 【DAC 12】

    move.w  d4, VDP_DATA       ; 写入 M2 底
    moveq   #10, d5           
.pad6: dbra d5, .pad6          
    PLAY_SAMPLE_CORE           ; 【DAC 13】

    move.w  #$0315, VDP_DATA   ; 写入 冒号 底
    moveq   #9, d5            
.pad7: dbra d5, .pad7         
    nop                        
    PLAY_SAMPLE_CORE           ; 【DAC 14】

    move.w  d1, VDP_DATA       ; 写入 S1 底
    moveq   #10, d5           
.pad8: dbra d5, .pad8          
    PLAY_SAMPLE_CORE           ; 【DAC 15】

    move.w  d3, VDP_DATA       ; 写入 S2 底

    movem.l (sp)+, d0-d5/a0-a1
    clr.b   VAR_VDP_BUSY
    move.w  (sp)+, sr
    rts
