; ==============================================================================
; utils.asm - MD EverDrive Audio 播放列表与调度引擎 (无感切换 + 惰性锚点洗牌版)
; ==============================================================================

MODE_NORM       equ 0  ; 顺序播放
MODE_RPT_ALL    equ 1  ; 循环播放
MODE_SGL_STOP   equ 2  ; 单曲停止
MODE_SGL_RPT    equ 3  ; 单曲循环
MODE_SHUF       equ 4  ; 随机播放

; --------------------------------------------------------
; Util_InitPlaylist: 开机初始化 (默认顺序模式)
; --------------------------------------------------------
Util_InitPlaylist:
    movem.l d0/a0, -(sp)
    
    clr.w   VAR_PLAY_MODE
    clr.w   VAR_PLAY_INDEX
    clr.b   VAR_LIST_DIRTY
    
    ; 开机抓取一次基准种子 (后续由 main.asm 中的 60Hz 不断异或扰动)
    move.w  $C00008, VAR_RNG_SEED
    move.w  $C00008, VAR_RNG_SEED+2

    bsr.w   Util_BuildLinearList
    bsr.w   Util_SyncCurrentTrack
    movem.l (sp)+, d0/a0
    rts

; --------------------------------------------------------
; Util_BuildLinearList: 构建 [1, 2, 3 ... N] 的线性数组
; --------------------------------------------------------
Util_BuildLinearList:
    movem.l d0-d1/a0, -(sp)
    lea     VAR_PLAYLIST, a0
    move.w  #TOTAL_TRACKS, d0
    subq.w  #1, d0
    moveq   #1, d1
.bll_loop:
    move.b  d1, (a0)+
    addq.b  #1, d1
    dbra    d0, .bll_loop
    
    movem.l (sp)+, d0-d1/a0
    rts

; --------------------------------------------------------
; Util_Random: 真 32 位 LCG 伪随机数发生器 (工业级常数版)
; 算法: Seed = (Seed * 1103515245 + 12345) MOD 2^32
; --------------------------------------------------------
Util_Random:
    movem.l d1-d3, -(sp)

    move.l  VAR_RNG_SEED, d1
    
    move.w  d1, d0              
    mulu.w  #$4E6D, d0          

    move.w  d1, d2
    mulu.w  #$41C6, d2          
    swap    d2
    clr.w   d2                  

    move.l  d1, d3
    swap    d3                  
    mulu.w  #$4E6D, d3          
    swap    d3
    clr.w   d3                  

    add.l   d2, d0
    add.l   d3, d0
    add.l   #$3039, d0          
    
    move.l  d0, VAR_RNG_SEED

    swap    d0                  
    andi.l  #$0000FFFF, d0      

    movem.l (sp)+, d1-d3        
    rts

; --------------------------------------------------------
; Util_ShufflePlaylist: 列表播完触底时的全表重洗算法 (带防撞车盾)
; --------------------------------------------------------
Util_ShufflePlaylist:
    movem.l d0-d4/a0, -(sp)
    
    ; 1. 单曲安全盾
    move.w  #TOTAL_TRACKS, d0
    cmp.w   #1, d0
    bls.w   .shuf_done
    
    ; 切歌重洗前先锁定静音电平，防止计算期间产生残音
    bsr.w   Util_SilenceAudioBuf
    
    ; 2. 记录洗牌前正在播放的歌曲 ID
    move.w  VAR_CUR_TRACK, d4
    
    bsr.w   Util_BuildLinearList        
    
    move.w  #TOTAL_TRACKS, d3
    subq.w  #1, d3
.shuf_loop:
    tst.w   d3
    ble.s   .shuf_anti_repeat
    
    bsr.w   Util_Random
    
    ; 高位映射消除取模偏差: d0 落在 [0 .. d3]
    move.w  d3, d1
    addq.w  #1, d1
    mulu.w  d1, d0
    swap    d0

    lea     VAR_PLAYLIST, a0
    move.b  (a0, d3.w), d1
    move.b  (a0, d0.w), d2
    move.b  d2, (a0, d3.w)
    move.b  d1, (a0, d0.w)
    
    subq.w  #1, d3
    bra.s   .shuf_loop

.shuf_anti_repeat:
    ; 3. 智能防撞车机制：确保新一轮首曲不等于上一轮末曲
    lea     VAR_PLAYLIST, a0
    moveq   #0, d0
    move.b  (a0), d0
    cmp.w   d4, d0
    bne.s   .shuf_done
    
    move.b  1(a0), d1
    move.b  d1, (a0)
    move.b  d0, 1(a0)

.shuf_done:
    movem.l (sp)+, d0-d4/a0
    rts

; --------------------------------------------------------
; ★ 新增 Util_ShufflePlaylist_Anchor: 锚点置顶洗牌算法
; 将当前曲目固定锚定在 VAR_PLAYLIST[0] (VAR_PLAY_INDEX = 0)，
; 仅对 VAR_PLAYLIST[1 .. TOTAL_TRACKS-1] 进行 Fisher-Yates 洗牌。
; --------------------------------------------------------
Util_ShufflePlaylist_Anchor:
    movem.l d0-d3/a0, -(sp)
    
    clr.w   VAR_PLAY_INDEX              ; 当前曲固定锚定在索引 0
    
    move.w  #TOTAL_TRACKS, d0
    cmp.w   #1, d0
    bls.s   .shuf_a_done
    
    bsr.w   Util_BuildLinearList
    
    ; 将 VAR_CUR_TRACK 交换到 VAR_PLAYLIST[0]
    lea     VAR_PLAYLIST, a0
    move.w  VAR_CUR_TRACK, d0
    subq.w  #1, d0                      ; d0 = 当前曲在线性表中的索引
    move.b  (a0), d1                    ; d1 = VAR_PLAYLIST[0] (即 1)
    move.b  (a0, d0.w), d2              ; d2 = VAR_CUR_TRACK
    move.b  d2, (a0)                    ; VAR_PLAYLIST[0] = VAR_CUR_TRACK
    move.b  d1, (a0, d0.w)              ; 原位置放入 1
    
    ; 仅对索引 [1 .. TOTAL_TRACKS-1] 区间进行洗牌
    move.w  #TOTAL_TRACKS, d3
    subq.w  #1, d3
.shuf_a_loop:
    cmp.w   #1, d3
    ble.s   .shuf_a_done                ; d3 <= 1 时终止，绝不触碰索引 0 的锚点曲目
    
    bsr.w   Util_Random
    
    ; 将随机数映射到 [1 .. d3] 范围: ((d0 * d3) >> 16) + 1
    mulu.w  d3, d0
    swap    d0
    addq.w  #1, d0
    
    lea     VAR_PLAYLIST, a0
    move.b  (a0, d3.w), d1
    move.b  (a0, d0.w), d2
    move.b  d2, (a0, d3.w)
    move.b  d1, (a0, d0.w)
    
    subq.w  #1, d3
    bra.s   .shuf_a_loop

.shuf_a_done:
    movem.l (sp)+, d0-d3/a0
    rts

; --------------------------------------------------------
; ★ 新增 Util_CommitPendingList: 切歌瞬间惰性列表兑现器
; 覆盖：按键上/下一曲、自然播完 EOF、快进/快退跨曲
; --------------------------------------------------------
Util_CommitPendingList:
    tst.b   VAR_LIST_DIRTY
    beq.s   .cpl_exit
    
    clr.b   VAR_LIST_DIRTY
    bsr.w   Util_SilenceAudioBuf        ; 切歌计算前先将 DAC 锁定为 $80 静音电平
    
    cmp.w   #MODE_SHUF, VAR_PLAY_MODE
    beq.s   .cpl_shuf
    
    ; 恢复线性列表并对齐当前曲目索引
    bsr.w   Util_BuildLinearList
    move.w  d0, -(sp)
    move.w  VAR_CUR_TRACK, d0
    subq.w  #1, d0
    move.w  d0, VAR_PLAY_INDEX
    move.w  (sp)+, d0
    rts

.cpl_shuf:
    bsr.w   Util_ShufflePlaylist_Anchor
.cpl_exit:
    rts

; --------------------------------------------------------
; Util_SyncCurrentTrack: 根据播放索引同步当前曲目号
; --------------------------------------------------------
Util_SyncCurrentTrack:
    movem.l d0-d1/a0, -(sp)
    lea     VAR_PLAYLIST, a0
    move.w  VAR_PLAY_INDEX, d0
    moveq   #0, d1
    move.b  (a0, d0.w), d1
    move.w  d1, VAR_CUR_TRACK
    movem.l (sp)+, d0-d1/a0
    rts

; --------------------------------------------------------
; Util_ChangeMode: 模式切换循环 (C 键触发，0 循环 O(1) 瞬时完成)
; --------------------------------------------------------
Util_ChangeMode:
    move.w  d0, -(sp)
    move.w  VAR_PLAY_MODE, d0
    addq.w  #1, d0
    cmp.w   #5, d0
    blt.s   .ok_mode
    moveq   #0, d0
.ok_mode:
    move.w  d0, VAR_PLAY_MODE

    cmp.w   #MODE_SHUF, d0
    beq.s   .is_shuf

    ; 非随机模式 (0..3)：若刚从随机切回顺序播放 (d0 == 0)，标记列表待重建
    tst.w   d0
    bne.s   .sync_linear_idx
    move.b  #1, VAR_LIST_DIRTY
.sync_linear_idx:
    ; 立即同步线性索引，确保随后立刻按快进/快退时边界判断准确
    move.w  VAR_CUR_TRACK, d0
    subq.w  #1, d0
    move.w  d0, VAR_PLAY_INDEX
    bra.s   .mode_done

.is_shuf:
    ; 切入随机模式：仅立起惰性洗牌标志，推迟到切歌静音瞬间洗牌
    move.b  #1, VAR_LIST_DIRTY

.mode_done:
    bsr.w   UI_ShowMode
    move.w  (sp)+, d0
    rts

; --------------------------------------------------------
; Util_NextTrack: 人工“下一曲”调度
; --------------------------------------------------------
Util_NextTrack:
    bsr.w   Util_CommitPendingList
    move.w  VAR_PLAY_INDEX, d0
    addq.w  #1, d0
    cmp.w   #TOTAL_TRACKS, d0
    blt.s   .ok_next
    
    cmp.w   #MODE_SHUF, VAR_PLAY_MODE
    bne.s   .no_reshuffle
    bsr.w   Util_ShufflePlaylist
.no_reshuffle:
    moveq   #0, d0
.ok_next:
    move.w  d0, VAR_PLAY_INDEX
    bsr.w   Util_SyncCurrentTrack
    rts

; --------------------------------------------------------
; Util_PrevTrack: 人工“上一曲”调度
; --------------------------------------------------------
Util_PrevTrack:
    bsr.w   Util_CommitPendingList
    move.w  VAR_PLAY_INDEX, d0
    subq.w  #1, d0
    bge.s   .ok_prev
    move.w  #TOTAL_TRACKS, d0
    subq.w  #1, d0
.ok_prev:
    move.w  d0, VAR_PLAY_INDEX
    bsr.w   Util_SyncCurrentTrack
    rts

; --------------------------------------------------------
; Util_HandleEOF: 播放自然结束时的调度中心
; --------------------------------------------------------
Util_HandleEOF:
    bsr.w   Util_CommitPendingList
    move.w  VAR_PLAY_MODE, d0

    cmp.w   #MODE_SGL_STOP, d0
    beq.w   .eof_stop
    
    cmp.w   #MODE_SGL_RPT, d0
    beq.w   .eof_rewind

    move.w  VAR_PLAY_INDEX, d1
    addq.w  #1, d1
    cmp.w   #TOTAL_TRACKS, d1
    blt.s   .eof_ok_next          
    
    cmp.w   #MODE_NORM, d0
    beq.w   .eof_stop_norm
    
    cmp.w   #MODE_SHUF, d0
    bne.s   .eof_reset_top        
    
    bsr.w   Util_ShufflePlaylist
    
.eof_reset_top:
    moveq   #0, d1                
    
.eof_ok_next:
    move.w  d1, VAR_PLAY_INDEX
    bsr.w   Util_SyncCurrentTrack 
    moveq   #0, d0                
    rts

.eof_stop_norm:
    clr.w   VAR_PLAY_INDEX
    bsr.w   Util_SyncCurrentTrack
    bsr.w   UI_ShowTrack
.eof_stop:
    moveq   #1, d0
    rts
    
.eof_rewind:
    moveq   #2, d0
    rts

; --------------------------------------------------------
; Util_NextTrack_Manual: 人工切歌 / 快进跨曲专用
; --------------------------------------------------------
Util_NextTrack_Manual:
    bsr.w   Util_CommitPendingList
    move.w  VAR_PLAY_INDEX, d1    
    addq.w  #1, d1
    cmp.w   #TOTAL_TRACKS, d1
    blt.s   .ok_next_m
    
    cmp.w   #MODE_SHUF, VAR_PLAY_MODE
    bne.s   .no_reshuffle_m
    bsr.w   Util_ShufflePlaylist        
.no_reshuffle_m:
    moveq   #0, d1                
    
.ok_next_m:
    move.w  d1, VAR_PLAY_INDEX
    bsr.w   Util_SyncCurrentTrack
    rts

; --------------------------------------------------------
; Util_PrevTrack_Manual: 人工切歌 / 快退跨曲专用
; --------------------------------------------------------
Util_PrevTrack_Manual:
    bsr.w   Util_CommitPendingList
    move.w  VAR_PLAY_INDEX, d1
    subq.w  #1, d1
    bge.s   .ok_prev_m
    move.w  #TOTAL_TRACKS, d1
    subq.w  #1, d1                
.ok_prev_m:
    move.w  d1, VAR_PLAY_INDEX
    bsr.w   Util_SyncCurrentTrack
    rts