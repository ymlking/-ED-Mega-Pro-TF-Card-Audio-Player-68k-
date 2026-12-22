; ==============================================================================
; EverDrive MD Pro 底层 SPI/FIFO 通信接口 (156 周期定宽 0 抖动修正版)
; ==============================================================================

ED_FIFO_DATA    equ $A130D0
ED_FIFO_STAT    equ $A130D2
VAR_STR_BUF     equ $FF2200  ; 分配一段 RAM 用于存储和拼接字符串路径

; --------------------------------------------------------
; 带音频维持的单字节 SPI 发送 (内联展开写操作，消除调用开销)
; --------------------------------------------------------
ED_Cmd_Tx_Inline:
    move.w  d1, -(sp)            ; [8]
    move.w  #$002B, ED_FIFO_DATA ; [16] '+'
    move.w  #$00D4, ED_FIFO_DATA ; [16] '~+'
    
    PLAY_SAMPLE_CORE             ; [30] 【补货 DAC 2】距入场 DAC 1 恰好 156 周期
    
    move.w  d0, d1               ; [4]
    andi.w  #$00FF, d0           ; [8]
    move.w  d0, ED_FIFO_DATA     ; [16]
    not.w   d1                   ; [4]
    andi.w  #$00FF, d1           ; [8]
    move.w  d1, ED_FIFO_DATA     ; [16]
    
    move.w  (sp)+, d1            ; [8]
    rts                          ; [16]

ED_FIFO_WR_8_Inline:
    andi.w  #$00FF, d0           ; [8]
    move.w  d0, ED_FIFO_DATA     ; [16]
    rts                          ; [16]

ED_FIFO_WR_8:
    andi.w  #$00FF, d0
    move.w  d0, ED_FIFO_DATA
    rts

; --------------------------------------------------------
; ★ 木马核心：ED_FIFO_RD_8 (严格锁定 154 周期 DAC 续命等待)
; --------------------------------------------------------
ED_FIFO_RD_8:
.wait_data:
    move.w  d0, -(sp)            ; [8]
    PLAY_SAMPLE_CORE             ; [30]
    moveq   #4, d0               ; [4]
.rd8_del:
    dbra    d0, .rd8_del         ; [54]
    move.w  (sp)+, d0            ; [8]
    
    move.w  ED_FIFO_STAT, d0     ; [16]
    andi.w  #$07FF, d0           ; [8]
    bne.s   .got_byte            ; [8 未跳 / 10 跳]
    
    nop                          ; [4]
    nop                          ; [4]
    bra.s   .wait_data           ; [10] (等待循环总计: 154 周期)

.got_byte:
    move.w  ED_FIFO_DATA, d0     ; [16]
    andi.w  #$00FF, d0           ; [8]
    rts                          ; [16]

ED_Cmd_Tx:
    move.w  d1, -(sp)
    move.w  #$002B, ED_FIFO_DATA ; '+'
    move.w  #$00D4, ED_FIFO_DATA ; '~+'
    move.w  d0, d1
    bsr.w   ED_FIFO_WR_8         
    not.w   d1
    move.w  d1, d0
    bsr.w   ED_FIFO_WR_8         
    move.w  (sp)+, d1
    rts

ED_CheckStatus:
    movem.l d1, -(sp)
    move.b  #$10, d0             
    bsr.w   ED_Cmd_Tx
    bsr.w   ED_FIFO_RD_8         
    bsr.w   ED_FIFO_RD_8         
    movem.l (sp)+, d1
    rts

; --------------------------------------------------------
; ED_FIFO_FLUSH: 强行清洗 FPGA 管道，防止切歌时出现上首歌的残音错乱
; --------------------------------------------------------
ED_FIFO_FLUSH:
.flush_loop:
    move.w  ED_FIFO_STAT, d0
    andi.w  #$07FF, d0           
    beq.s   .flush_done
    move.w  ED_FIFO_DATA, d0     
    bra.s   .flush_loop
.flush_done:
    rts
	
; --------------------------------------------------------
; ED_FileOpenDynamic: 动态获取ROM路径并打开同目录的 PCM
; --------------------------------------------------------
ED_FileOpenDynamic:
    movem.l d1-d4/d7/a0-a3, -(sp)  
    
    bsr.w   ED_FIFO_FLUSH
    
    move.b  #$31, d0
    bsr.w   ED_Cmd_Tx
    move.w  #0, d0              
    bsr.w   ED_FIFO_WR_8
    bsr.w   ED_FIFO_RD_8         
    
    move.w  d0, d2
    lsl.w   #8, d2              
    bsr.w   ED_FIFO_RD_8
    or.w    d0, d2              
    
    lea     VAR_STR_BUF, a0
    move.l  a0, a1              
.read_path:
    tst.w   d2
    beq.s   .path_done
    bsr.w   ED_FIFO_RD_8
    move.b  d0, (a0)+
    cmp.b   #'/', d0
    bne.s   .not_slash
    move.l  a0, a1              
.not_slash:
    subq.w  #1, d2
    bra.s   .read_path

.path_done:
    move.l  a1, a3              
    
    move.w  #TOTAL_TRACKS, d7
    cmp.w   #100, d7
    bhs.s   .is_3_digits        
    
.is_2_digits:
    lea     Name_Track01_2D(pc), a2
.copy_name_2d:
    move.b  (a2)+, d0
    move.b  d0, (a1)+
    bne.s   .copy_name_2d       
    
    moveq   #0, d0
    move.w  VAR_CUR_TRACK, d0
    divu.w  #10, d0             
    move.w  d0, d3              
    swap    d0                  
    add.b   #'0', d3
    add.b   #'0', d0
    
    move.b  d3, 5(a3)           
    move.b  d0, 6(a3)           
    bra.s   .send_new_path      

.is_3_digits:
    lea     Name_Track01_3D(pc), a2
.copy_name_3d:
    move.b  (a2)+, d0
    move.b  d0, (a1)+
    bne.s   .copy_name_3d       
    
    moveq   #0, d0
    move.w  VAR_CUR_TRACK, d0
    
    divu.w  #100, d0            
    move.w  d0, d3              
    swap    d0                  
    
    ext.l   d0
    divu.w  #10, d0             
    move.w  d0, d4              
    swap    d0                  
    
    add.b   #'0', d3
    add.b   #'0', d4
    add.b   #'0', d0
    
    move.b  d3, 3(a3)           
    move.b  d4, 4(a3)           
    move.b  d0, 5(a3)           

.send_new_path:
    lea     VAR_STR_BUF, a0
    move.l  a1, d2
    sub.l   a0, d2
    subq.w  #1, d2              

    move.b  #$C9, d0            
    bsr.w   ED_Cmd_Tx
    
    move.w  #$01, d0            
    bsr.w   ED_FIFO_WR_8
    
    move.w  d2, d0
    lsr.w   #8, d0
    bsr.w   ED_FIFO_WR_8        
    move.w  d2, d0
    bsr.w   ED_FIFO_WR_8        

.send_loop:
    move.b  (a0)+, d0
    bsr.w   ED_FIFO_WR_8
    subq.w  #1, d2
    bne.s   .send_loop

    bsr.w   ED_CheckStatus      
    movem.l (sp)+, d1-d4/d7/a0-a3 
    rts

Name_Track01_2D:
    dc.b "TRACK01.PCM", 0
    even

Name_Track01_3D:
    dc.b "TRK001.PCM", 0
    even

; --------------------------------------------------------
; ED_CheckEOF: 检查剩余可读字节
; --------------------------------------------------------
ED_CheckEOF:
    movem.l d1-d2, -(sp)
    move.b  #$D5, d0
    bsr.w   ED_Cmd_Tx
    
    moveq   #0, d2
    moveq   #7, d1
.read_avb:
    bsr.w   ED_FIFO_RD_8
    or.b    d0, d2
    dbra    d1, .read_avb

    move.l  d2, d0              
    movem.l (sp)+, d1-d2
    rts

; --------------------------------------------------------
; ED_RewindFile / ED_SeekFile
; --------------------------------------------------------
ED_RewindFile:
    movem.l d1, -(sp)
    move.b  #$CF, d0
    bsr.w   ED_Cmd_Tx
    
    moveq   #0, d0
    bsr.w   ED_FIFO_WR_8
    bsr.w   ED_FIFO_WR_8
    bsr.w   ED_FIFO_WR_8
    bsr.w   ED_FIFO_WR_8
    
    bsr.w   ED_CheckStatus
    movem.l (sp)+, d1
    rts

ED_SeekFile:
    movem.l d0-d1/d4, -(sp)
    move.l  d0, d4

    bsr.w   ED_FIFO_FLUSH       

    move.b  #$CF, d0
    bsr.w   ED_Cmd_Tx

    rol.l   #8, d4
    move.w  d4, d0
    bsr.w   ED_FIFO_WR_8
    rol.l   #8, d4
    move.w  d4, d0
    bsr.w   ED_FIFO_WR_8
    rol.l   #8, d4
    move.w  d4, d0
    bsr.w   ED_FIFO_WR_8
    rol.l   #8, d4
    move.w  d4, d0
    bsr.w   ED_FIFO_WR_8

    bsr.w   ED_CheckStatus
    movem.l (sp)+, d0-d1/d4
    rts
	
; ==============================================================================
; ★ 终极特洛伊木马：ED_FileRead (全链路 156 周期对齐版)
; ==============================================================================
ED_FileRead:
    ; ★ 入场立刻喂食 DAC（距主循环上次喂食约 164 周期），并仅压栈保护 d4 (12周期)
    PLAY_SAMPLE_CORE             ; [30] 【补货 DAC 1】
    move.l  d4, -(sp)            ; [12]

.read_loop:
    tst.l   d2                   ; [6]
    beq.w   .done_success        ; [12]
    
    move.l  #1024, d3            ; [12]
    cmp.l   d3, d2               ; [8]
    bge.s   .got_block           ; [10]
    move.l  d2, d3
.got_block:
    move.b  #$CA, d0             ; [8]
    bsr.w   ED_Cmd_Tx_Inline     ; (内部在第 156 周期精准执行【补货 DAC 2】)

    ; 发送第 1 字节 (距【补货 DAC 2】110 + 52 = 162 周期)
    move.l  d3, d4               ; [4]
    rol.l   #8, d4               ; [24]
    move.w  d4, d0               ; [4]
    andi.w  #$00FF, d0           ; [8]
    move.w  d0, ED_FIFO_DATA     ; [16]
    
    PLAY_SAMPLE_CORE             ; [30] 【补货 DAC 3】

    ; 发送第 2、3 字节 (30 + 52 + 52 + 20 = 154 周期)
    rol.l   #8, d4               ; [24]
    move.w  d4, d0               ; [4]
    andi.w  #$00FF, d0           ; [8]
    move.w  d0, ED_FIFO_DATA     ; [16]
    rol.l   #8, d4               ; [24]
    move.w  d4, d0               ; [4]
    andi.w  #$00FF, d0           ; [8]
    move.w  d0, ED_FIFO_DATA     ; [16]
    nop                          ; [4]
    nop                          ; [4]
    nop                          ; [4]
    nop                          ; [4]
    nop                          ; [4]
    
    PLAY_SAMPLE_CORE             ; [30] 【补货 DAC 4】

    ; 发送第 4 字节，并无缝衔接进入 ED_FIFO_RD_8 (避免背靠背双喂)
    rol.l   #8, d4               ; [24]
    move.w  d4, d0               ; [4]
    andi.w  #$00FF, d0           ; [8]
    move.w  d0, ED_FIFO_DATA     ; [16]
    moveq   #4, d0               ; [4]
.pre_rd8_del:
    dbra    d0, .pre_rd8_del     ; [54]

    bsr.w   ED_FIFO_RD_8         ; [18] (进入后立刻执行【补货 DAC 5】并保持 154 周期律动)
    tst.b   d0
    bne.w   .done_error              
    
    move.w  d3, d4               
    beq.w   .skip_data
    
    lea     $A130D1, a0          
    lea     $A130D2, a2          

    cmp.w   #1024, d4
    bne.w   .rem_loop            

; ----------------------------------------------------
; 核心 1：等待 1024 字节全部就绪 (无栈操作，0 跳出断层版)
; ----------------------------------------------------
.wait_fifo_1024:
    PLAY_SAMPLE_CORE             ; [26] ★ 先喂 DAC，确保跳出循环时节拍不断层！
    
    move.w  (a2), d0             ; [12]
    andi.w  #$07FF, d0           ; [8]
    cmp.w   #1024, d0            ; [8]
    bcc.s   .got_1024            ; [8 未跳 / 10 跳]
    
    moveq   #6, d0               ; [4]
.wf_del1: 
    dbra    d0, .wf_del1         ; [74]
    nop                          ; [4]
    bra.s   .wait_fifo_1024      ; [10] (总计恰好 154 周期)

.got_1024:
    ; 利用原本的 110 周期垫片窗口完成制式分流 (NTSC 依然严格等于 110 周期，0 改动)
    moveq   #6, d0               ; [4]
.got_1024_pad:
    dbra    d0, .got_1024_pad    ; [74]
    move.w  #128-1, d1           ; [8]
    tst.b   VAR_CUR_REGION       ; [16] 0=NTSC, $FF=PAL
    bne.s   .safe_io_loop_pal    ; [8 未跳(NTSC总计110c) / 10 跳(PAL)]

; ----------------------------------------------------
; 核心 2A：NTSC 8 字节数据暴冲提取 (156 周期，保持原样)
; ----------------------------------------------------
.safe_io_loop:
    PLAY_SAMPLE_CORE             ; [26]
    
    move.b  (a0), (a1)+          ; [12]
    move.b  (a0), (a1)+          ; [12]
    move.b  (a0), (a1)+          ; [12]
    move.b  (a0), (a1)+          ; [12]
    move.b  (a0), (a1)+          ; [12]
    move.b  (a0), (a1)+          ; [12]
    move.b  (a0), (a1)+          ; [12]
    move.b  (a0), (a1)+          ; [12] (8次共 96 周期)
    
    nop                          ; [4]
    nop                          ; [4]
    nop                          ; [4]  (12 周期垫片)
    dbra    d1, .safe_io_loop    ; [10]
    nop                          ; [4]
    PLAY_SAMPLE_CORE             ; ★ 第 128 轮结束的收尾拍！
    bra.s   .skip_data           ; [10]

; ----------------------------------------------------
; ★ 核心 2B：PAL 专属 8 字节数据暴冲提取 (154 周期，消除中间塌陷)
; ----------------------------------------------------
.safe_io_loop_pal:
    PLAY_SAMPLE_CORE             ; [26]
    
    move.b  (a0), (a1)+          ; [12]
    move.b  (a0), (a1)+          ; [12]
    move.b  (a0), (a1)+          ; [12]
    move.b  (a0), (a1)+          ; [12]
    move.b  (a0), (a1)+          ; [12]
    move.b  (a0), (a1)+          ; [12]
    move.b  (a0), (a1)+          ; [12]
    move.b  (a0), (a1)+          ; [12] (8次共 96 周期)
    
    exg     d0, d0               ; [6]  ★ 6周期 exg + 4周期 nop = 10 周期 (比 NTSC 精准快 2 周期！)
    nop                          ; [4]
    dbra    d1, .safe_io_loop_pal; [10]
    PLAY_SAMPLE_CORE             ; ★ 第 128 轮结束的收尾拍！
    bra.s   .skip_data           ; [10]

; ----------------------------------------------------
; 尾件处理 (处理不足 1024 字节的情况)
; ----------------------------------------------------
.rem_loop:
    subq.w  #1, d4               
.wait_fifo_1:
    PLAY_SAMPLE_CORE
    moveq   #5, d0
.wf_del2: 
    dbra    d0, .wf_del2
    move.w  (a2), d0
    andi.w  #$07FF, d0           
    beq.s   .wait_fifo_1
    move.b  (a0), (a1)+
    dbra    d4, .wait_fifo_1

.skip_data:
    add.l   d3, VAR_FILE_POS     
    sub.l   d3, d2
    bra.w   .read_loop

.done_success:
    moveq   #0, d0               
    bra.s   .exit
.done_error:
    moveq   #1, d0               
.exit:
    move.l  (sp)+, d4            ; [12] 极速恢复 d4 并返回
    rts                          ; [16]