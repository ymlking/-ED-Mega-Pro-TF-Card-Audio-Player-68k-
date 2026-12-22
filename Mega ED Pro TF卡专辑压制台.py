#!/usr/bin/env python3
# -*- coding: utf-8 -*-
# 编译命令: pyinstaller --noconsole --onefile --name "Mega ED Pro TF卡专辑压制台" "Mega ED Pro TF卡专辑压制台.py"

import os
import sys
import subprocess
import tkinter as tk
from tkinter import ttk, filedialog, messagebox, scrolledtext
import threading
import json

try:
    from PIL import Image, ImageDraw, ImageFont
except ImportError:
    import tkinter.messagebox as msg
    msg.showerror("缺少依赖库", "请先运行：pip install pillow")
    sys.exit()

# 隐藏控制台窗口配置 (针对打包后的环境)
CREATE_NO_WINDOW = 0x08000000 if sys.platform == 'win32' else 0

# =====================================================================
# 路径配置 (确保 src 与 MD_Album 在同一级)
# =====================================================================
if getattr(sys, 'frozen', False):
    CURRENT_DIR = os.path.dirname(sys.executable)
else:
    CURRENT_DIR = os.path.dirname(os.path.abspath(__file__))

SRC_DIR = os.path.join(CURRENT_DIR, "src")
OUTPUT_DIR = os.path.join(CURRENT_DIR, "MD_Album")
ROM_OUTPUT = os.path.join(OUTPUT_DIR, "Album.bin")

# 强绑定三个工具在 src 文件夹下的绝对路径
ASM68K_EXE = os.path.join(SRC_DIR, "asm68k.exe")
SJASMPLUS_EXE = os.path.join(SRC_DIR, "sjasmplus.exe")
FFMPEG_EXE = os.path.join(SRC_DIR, "ffmpeg.exe")

# 强绑定所有中间件生成的 inc 文件位置到 src 下
CONFIG_INC = os.path.join(SRC_DIR, "config.inc")
TRACK_TIMES_INC = os.path.join(SRC_DIR, "track_times.inc")
UI_DATA_INC = os.path.join(SRC_DIR, "ui_data.inc")

# 确保文件夹存在
for d in [SRC_DIR, OUTPUT_DIR]:
    os.makedirs(d, exist_ok=True)


class MegaDriveAlbumBuilder(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title("Mega ED Pro TF卡专辑压制台(68K版本)")
        self.minsize(820, 680)
        self.config(bg="#F5F5F7") 

        self.style = ttk.Style()
        self.style.configure(".", font=("宋体", 10))
        self.style.configure("Title.TLabel", font=("Microsoft YaHei", 14, "bold"), foreground="#2c3e50")

        self.tracks = []
        self.MAX_TRACKS = 254
        self.create_widgets()

    # =====================================================================
    # GUI 界面构建
    # =====================================================================
    def create_widgets(self):
        main_frame = ttk.Frame(self)
        main_frame.pack(fill=tk.BOTH, expand=True, padx=20, pady=15)
        
        title_label = ttk.Label(main_frame, text="Mega ED Pro TF卡专辑压制台(68K版本)", style="Title.TLabel")
        title_label.pack(pady=(0, 10))
        
        # 列表区域
        list_outer_frame = ttk.LabelFrame(main_frame, text=f"播放列表 (最多 {self.MAX_TRACKS} 首)", padding="10")
        list_outer_frame.pack(fill=tk.BOTH, expand=True, pady=(0, 10))
        
        left_list_frame = ttk.Frame(list_outer_frame)
        left_list_frame.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        
        scrollbar = ttk.Scrollbar(left_list_frame, orient=tk.VERTICAL)
        self.track_listbox = tk.Listbox(left_list_frame, height=12, font=("Consolas", 10), selectmode=tk.EXTENDED, exportselection=False, yscrollcommand=scrollbar.set)
        scrollbar.config(command=self.track_listbox.yview)
        scrollbar.pack(side=tk.RIGHT, fill=tk.Y)
        self.track_listbox.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        self.track_listbox.bind('<<ListboxSelect>>', self.on_track_select)
        
        # 列表按钮区域
        btn_frame = ttk.Frame(list_outer_frame)
        btn_frame.pack(side=tk.LEFT, fill=tk.Y, padx=(10, 10))
        
        ttk.Button(btn_frame, text="添加曲目...", command=self.add_track).pack(fill=tk.X, pady=2)
        ttk.Button(btn_frame, text="移除选中", command=self.remove_track).pack(fill=tk.X, pady=2)
        ttk.Button(btn_frame, text="上移", command=lambda: self.move_track(-1)).pack(fill=tk.X, pady=2)
        ttk.Button(btn_frame, text="下移", command=lambda: self.move_track(1)).pack(fill=tk.X, pady=2)
        ttk.Button(btn_frame, text="清空列表", command=self.clear_tracks).pack(fill=tk.X, pady=2)
        
        # ★ 工程保存/载入功能
        ttk.Separator(btn_frame, orient=tk.HORIZONTAL).pack(fill=tk.X, pady=10)
        self.btn_save_proj = ttk.Button(btn_frame, text="💾 保存工程", command=self.save_project)
        self.btn_save_proj.pack(fill=tk.X, pady=2)
        self.btn_load_proj = ttk.Button(btn_frame, text="📂 载入工程", command=self.load_project)
        self.btn_load_proj.pack(fill=tk.X, pady=2)

        # 单曲信息编辑区域
        edit_frame = ttk.LabelFrame(list_outer_frame, text="单曲排版信息编辑", padding="10")
        edit_frame.pack(side=tk.RIGHT, fill=tk.BOTH, expand=False, ipadx=10)
        
        vcmd = (self.register(self.validate_byte_length), '%P')

        self.edit_orig_name_var = tk.StringVar(value="[未选择曲目]")
        ttk.Label(edit_frame, text="原始文件名:").pack(anchor=tk.W)
        self.orig_name_entry = ttk.Entry(edit_frame, textvariable=self.edit_orig_name_var, state="readonly", width=28)
        self.orig_name_entry.pack(fill=tk.X, pady=(0, 5))
        
        ttk.Label(edit_frame, text="艺术家 (最长13汉字/26字符):").pack(anchor=tk.W)
        self.edit_custom_artist_var = tk.StringVar()
        ttk.Entry(edit_frame, textvariable=self.edit_custom_artist_var, validate="key", validatecommand=vcmd, width=28).pack(fill=tk.X, pady=2)

        ttk.Label(edit_frame, text="歌曲名 (最长13汉字/26字符):").pack(anchor=tk.W, pady=(5,0))
        self.edit_custom_name_var = tk.StringVar()
        ttk.Entry(edit_frame, textvariable=self.edit_custom_name_var, validate="key", validatecommand=vcmd, width=28).pack(fill=tk.X, pady=2)
        
        self.btn_save_edit = ttk.Button(edit_frame, text="保存信息修改", command=self.save_track_edit)
        self.btn_save_edit.pack(fill=tk.X, pady=(15, 0))
        
        # 底部操作区域
        action_frame = ttk.Frame(main_frame)
        action_frame.pack(fill=tk.X, pady=(0, 5))

        # 选项区域
        options_frame = ttk.Frame(action_frame)
        options_frame.pack(fill=tk.X, pady=(0, 10))
        
        # ★ 第一行：清理选项 + 声道模式 (归位)
        top_options_frame = ttk.Frame(options_frame)
        top_options_frame.pack(fill=tk.X, pady=(0, 5))
        
        self.clean_temp_var = tk.BooleanVar(value=True)
        self.chk_clean = tk.Checkbutton(top_options_frame, text="压制前清空输出目录，压制后清理 src 编译垃圾", variable=self.clean_temp_var, bg="#F5F5F7")
        self.chk_clean.pack(side=tk.LEFT)
        
        ttk.Label(top_options_frame, text="声道模式:").pack(side=tk.LEFT, padx=(30, 5))
        self.channel_mode_var = tk.StringVar(value="复合单声道")
        self.combo_channel = ttk.Combobox(top_options_frame, textvariable=self.channel_mode_var, values=["复合单声道", "左声道", "右声道"], state="readonly", width=12)
        self.combo_channel.pack(side=tk.LEFT)
        
        # ★ 第二行：均衡设定
        lufs_frame = ttk.Frame(options_frame)
        lufs_frame.pack(fill=tk.X)

        self.var_normalize = tk.BooleanVar(value=False)
        self.chk_normalize = tk.Checkbutton(lufs_frame, text="开启双次扫描响度均衡", variable=self.var_normalize, bg="#F5F5F7", command=self.on_normalize_toggle)
        self.chk_normalize.pack(side=tk.LEFT)
        
        # 隐藏的全局 LUFS 控制器 (将在其右侧留出 30 像素)
        self.global_lufs_frame = ttk.Frame(lufs_frame)
        self.var_global_lufs = tk.DoubleVar(value=-14.0)
        self.lbl_lufs_val = ttk.Label(self.global_lufs_frame, text="-14.0 LUFS", foreground="#0078D7", font=("Consolas", 10, "bold"))
        self.lbl_lufs_val.pack(side=tk.LEFT, padx=(0, 5))
        self.scale_global_lufs = ttk.Scale(self.global_lufs_frame, variable=self.var_global_lufs, from_=-24.0, to=-5.0, orient=tk.HORIZONTAL, length=140, command=self.update_lufs_label)
        self.scale_global_lufs.pack(side=tk.LEFT)
        self.scale_global_lufs.bind("<ButtonRelease-1>", lambda e: self.refresh_listbox())
        
        # 核心压制按钮
        self.compile_btn = tk.Button(action_frame, text="💿 一 键 压 制 专 辑 ROM", bg="#0078D7", fg="white", 
                                   font=("Microsoft YaHei", 12, "bold"), bd=0, cursor="hand2", command=self.start_build_thread)
        self.compile_btn.pack(fill=tk.X, ipady=8)
        
        log_frame = ttk.LabelFrame(main_frame, text="操作日志", padding="5")
        log_frame.pack(fill=tk.BOTH, expand=True, pady=(5,0))
        self.log_box = scrolledtext.ScrolledText(log_frame, wrap=tk.WORD, font=("Consolas", 9), height=8, bg="#1E1E1E", fg="#00FF00", bd=0)
        self.log_box.pack(fill=tk.BOTH, expand=True)

    # =====================================================================
    # GUI 辅助控制与验证
    # =====================================================================
    def validate_byte_length(self, text):
        return len(text.encode('gbk', errors='ignore')) <= 26

    def truncate_to_26_bytes(self, text):
        encoded = text.encode('gbk', errors='ignore')
        if len(encoded) > 26:
            return encoded[:26].decode('gbk', errors='ignore')
        return text

    def on_normalize_toggle(self):
        if self.var_normalize.get():
            # ★ 开启时，在复选框右侧留出 30 像素间距
            self.global_lufs_frame.pack(side=tk.LEFT, padx=(30, 0))
        else:
            self.global_lufs_frame.pack_forget()
        self.refresh_listbox()

    def update_lufs_label(self, val):
        self.lbl_lufs_val.config(text=f"{float(val):.1f} LUFS")

    def set_ui_state(self, state):
        for child in self.winfo_children():
            for widget in child.winfo_children():
                if isinstance(widget, (ttk.Button, tk.Button, ttk.Entry)):
                    try: widget.config(state=state)
                    except: pass
        
        self.chk_clean.config(state=state)
        self.chk_normalize.config(state=state)
        self.combo_channel.config(state=state)
        
        if state == "disabled":
            self.scale_global_lufs.config(state="disabled")
        else:
            if self.var_normalize.get():
                self.scale_global_lufs.config(state="normal")

        if state == "normal":
            self.compile_btn.config(state="normal", text="💿 一 键 压 制 专 辑 ROM", bg="#0078D7")
        else:
            self.compile_btn.config(state="disabled", text="⚙ 压 制 中，请 稍 候...", bg="#555555")

    def log(self, text):
        def _update_ui():
            self.log_box.insert(tk.END, text + "\n")
            self.log_box.see(tk.END)
            self.update_idletasks()
        self.after(0, _update_ui)

    # =====================================================================
    # 工程保存与读取
    # =====================================================================
    def save_project(self):
        if not self.tracks: return
        filepath = filedialog.asksaveasfilename(title="保存 MD 专辑工程", defaultextension=".json", filetypes=[("JSON 工程文件", "*.json")])
        if filepath:
            try:
                with open(filepath, 'w', encoding='utf-8') as f: 
                    json.dump(self.tracks, f, ensure_ascii=False, indent=2)
                self.log(f"[*] 工程已成功保存至: {filepath}")
            except Exception as e: 
                self.log(f"[!] 保存工程失败: {e}")

    def load_project(self):
        filepath = filedialog.askopenfilename(title="载入 MD 专辑工程", filetypes=[("JSON 工程文件", "*.json")])
        if filepath:
            try:
                with open(filepath, 'r', encoding='utf-8') as f: 
                    data = json.load(f)
                valid_tracks = []; missing = 0
                for t in data:
                    if os.path.exists(t.get('path', '')): valid_tracks.append(t)
                    else: missing += 1
                self.tracks = valid_tracks[:self.MAX_TRACKS]
                self.refresh_listbox()
                self.log(f"[*] 工程载入成功！恢复了 {len(self.tracks)} 首曲目。")
                if missing > 0: 
                    messagebox.showwarning("源文件丢失", f"有 {missing} 首曲目的原文件丢失已被剔除！")
            except Exception as e: 
                self.log(f"[!] 读取工程失败: {e}")

    # =====================================================================
    # 列表操作逻辑
    # =====================================================================
    def refresh_listbox(self):
        self.track_listbox.delete(0, tk.END)
        total_len = len(self.tracks)
        show_lufs = self.var_normalize.get()
        lufs_val = self.var_global_lufs.get()

        for i, t in enumerate(self.tracks):
            artist = t['custom_artist']
            name = t['custom_name']
            
            base_str = f"{i+1:03d}. {artist} - {name}" if total_len > 99 else f"{i+1:02d}. {artist} - {name}"
            
            if show_lufs:
                base_str += f"  [均衡: {lufs_val:.1f} LUFS]"
                
            self.track_listbox.insert(tk.END, base_str)

    def on_track_select(self, event):
        sel = self.track_listbox.curselection()
        if len(sel) == 1:
            idx = sel[0]
            t = self.tracks[idx]
            self.edit_orig_name_var.set(t['original_name'])
            self.edit_custom_artist_var.set(t['custom_artist'])
            self.edit_custom_name_var.set(t['custom_name'])
            self.track_listbox.see(idx)

    def save_track_edit(self):
        sel = self.track_listbox.curselection()
        if len(sel) == 1:
            idx = sel[0]
            self.tracks[idx]['custom_name'] = self.edit_custom_name_var.get().strip()
            self.tracks[idx]['custom_artist'] = self.edit_custom_artist_var.get().strip()
            self.refresh_listbox()
            self.track_listbox.selection_set(idx)

    def add_track(self):
        if len(self.tracks) >= self.MAX_TRACKS:
            messagebox.showwarning("限制", f"最多支持添加 {self.MAX_TRACKS} 首曲目！")
            return
            
        files = filedialog.askopenfilenames(
            title="选择音频文件", 
            filetypes=[
                ("常见音频", "*.wav *.mp3 *.flac *.m4a *.ogg *.aac *.wma"), 
                ("所有文件", "*.*")
            ]
        )
        for f in files:
            if len(self.tracks) < self.MAX_TRACKS:
                norm_f = os.path.normpath(f)
                orig_name = os.path.splitext(os.path.basename(norm_f))[0]
                
                if ' - ' in orig_name:
                    parts = orig_name.split(' - ', 1)
                    artist, name = parts[0].strip(), parts[1].strip()
                elif '-' in orig_name:
                    parts = orig_name.split('-', 1)
                    artist, name = parts[0].strip(), parts[1].strip()
                else:
                    artist, name = "未知艺术家", orig_name.strip()
                    
                artist = self.truncate_to_26_bytes(artist)
                name = self.truncate_to_26_bytes(name)
                
                self.tracks.append({
                    'path': norm_f, 
                    'original_name': orig_name, 
                    'custom_name': name, 
                    'custom_artist': artist
                })
        self.refresh_listbox()
        if self.tracks: self.track_listbox.see(tk.END)

    def remove_track(self):
        sel = self.track_listbox.curselection()
        if sel:
            # 1. 记录删除前，滚动条的当前位置
            y_pos = self.track_listbox.yview()
            
            # 2. 执行删除
            for idx in sorted(sel, reverse=True): 
                self.tracks.pop(idx)
                
            # 3. 刷新列表 (此时 Listbox 会被清空重建，滚动条默认回顶)
            self.refresh_listbox()
            
            if self.tracks: 
                # 智能计算新的焦点位置 (如果删的是最后一项，则选中新的最后项)
                new_idx = min(sel[0], len(self.tracks) - 1)
                
                # 4. 重新选中并激活焦点 (activate 负责恢复那个表示焦点的虚线框)
                self.track_listbox.selection_set(new_idx)
                self.track_listbox.activate(new_idx)
                
                # 5. 原封不动地恢复滚动条位置，防止画面猛跳到开头
                self.track_listbox.yview_moveto(y_pos[0])
                
                # 双保险：如果恢复滚动条后发现该项目不可见，强制滚动到它
                self.track_listbox.see(new_idx)
                
                # 6. ★ 关键：手动触发一次选中事件，强制右侧编辑面板同步更新
                self.track_listbox.event_generate("<<ListboxSelect>>")
            else:
                # 7. 如果列表删空了，顺手清空右侧编辑面板残留的数据
                self.edit_orig_name_var.set("[未选择曲目]")
                self.edit_custom_artist_var.set("")
                self.edit_custom_name_var.set("")

    def move_track(self, direction):
        sel = self.track_listbox.curselection()
        if not sel: return
        indices = list(sel)
        new_sel = []
        if direction == -1:
            indices.sort()
            for idx in indices:
                if idx > 0 and (idx - 1) not in indices:
                    self.tracks[idx], self.tracks[idx - 1] = self.tracks[idx - 1], self.tracks[idx]
                    new_sel.append(idx - 1)
                else: new_sel.append(idx)
        elif direction == 1:
            indices.sort(reverse=True)
            for idx in indices:
                if idx < len(self.tracks) - 1 and (idx + 1) not in indices:
                    self.tracks[idx], self.tracks[idx + 1] = self.tracks[idx + 1], self.tracks[idx]
                    new_sel.append(idx + 1)
                else: new_sel.append(idx)
        
        self.refresh_listbox()
        
        for idx in new_sel: 
            self.track_listbox.selection_set(idx)
            
        if new_sel:
            target_idx = new_sel[0] if direction == -1 else new_sel[-1]
            self.track_listbox.see(target_idx)

    def clear_tracks(self):
        self.tracks.clear()
        self.refresh_listbox()
        if self.tracks: 
            self.track_listbox.see(tk.END)

    # =====================================================================
    # 核心图像处理：PIL 图像转 4bpp 汇编
    # =====================================================================
    def extract_tiles_to_asm(self, img, start_tx, start_ty, w_tiles, h_tiles):
        pixels = img.load()
        asm_lines = []
        for ty in range(start_ty, start_ty + h_tiles):
            for tx in range(start_tx, start_tx + w_tiles):
                block_data = bytearray(32)
                for y in range(8):
                    for x in range(8):
                        if pixels[tx*8 + x, ty*8 + y] > 190:
                            block_data[y * 4 + (x // 2)] |= (15 << 4) if x % 2 == 0 else 15
                
                for i in range(0, 32, 4):
                    val = (block_data[i]<<24) | (block_data[i+1]<<16) | (block_data[i+2]<<8) | block_data[i+3]
                    asm_lines.append(f"    dc.l ${val:08X}")
        return "\n".join(asm_lines)

    # =====================================================================
    # 压制主线程
    # =====================================================================
    def start_build_thread(self):
        if not self.tracks:
            messagebox.showinfo("提示", "播放列表为空，请先添加音频！")
            return
        
        self.set_ui_state("disabled")
        self.log_box.delete(1.0, tk.END)
        threading.Thread(target=self.build_process, daemon=True).start()

    def build_process(self):
        try:
            total_tracks = len(self.tracks)
            self.log(f"[*] 准备压制 {total_tracks} 首曲目，开始初始化...")

            if not os.path.exists(FFMPEG_EXE):
                self.log(f"[致命错误] 找不到 {FFMPEG_EXE}，请确保工具放在 src 目录下！")
                return

            if self.clean_temp_var.get():
                self.log("[*] 正在清理 MD_Album 目录旧文件...")
                for f in os.listdir(OUTPUT_DIR):
                    file_path = os.path.join(OUTPUT_DIR, f)
                    if os.path.isfile(file_path):
                        try: os.remove(file_path)
                        except Exception: pass

            # =========================================================
            # Step 1: 音频转换 (生成 PCM、track_times.inc)
            # =========================================================
            track_times = []
            track_bytes = []
            
            with open(CONFIG_INC, "w") as f:
                f.write(f"TOTAL_TRACKS equ {total_tracks}\n")

            # 构造 FFmpeg 的声学滤镜链条前置
            channel_mode = self.channel_mode_var.get()
            if channel_mode == "左声道":
                pan_filter = "pan=mono|c0=FL"
            elif channel_mode == "右声道":
                pan_filter = "pan=mono|c0=FR"
            else: 
                pan_filter = "pan=mono|c0=0.5*c0+0.5*c1"

            # 8-bit YM2612 的神级滤镜组合：强力防破音压缩 + 抖动白噪掩蔽底层失真
            base_compressor = "acompressor=ratio=4:makeup=2"
            base_dither = "aresample=dither_method=triangular"

            use_lufs = self.var_normalize.get()
            lufs_val = self.var_global_lufs.get()

            for i, t in enumerate(self.tracks):
                if total_tracks < 100:
                    filename = f"TRACK{i+1:02d}.PCM"
                else:
                    filename = f"TRK{i+1:03d}.PCM"
                    
                pcm_out = os.path.join(OUTPUT_DIR, filename)
                wav_in = t['path']
                
                # LUFS 响度均衡判定流
                # LUFS 响度均衡判定流
                if use_lufs:
                    self.log(f"[*] 扫描音频 [{i+1}/{total_tracks}] (分析动态)...")
                    pass1_cmd = [
                        FFMPEG_EXE, "-y", "-i", wav_in,
                        "-filter:a", f"loudnorm=I={lufs_val}:TP=-1.0:LRA=11:print_format=json",
                        "-f", "null", "-"
                    ]
                    
                    res1 = subprocess.run(
                        pass1_cmd, 
                        stdout=subprocess.PIPE, 
                        stderr=subprocess.PIPE, 
                        creationflags=CREATE_NO_WINDOW
                    )
                    
                    try:
                        if res1.stderr:
                            stderr_text = res1.stderr.decode('utf-8', errors='ignore')
                        else:
                            stderr_text = ""
                        
                        json_start = stderr_text.rfind("{")
                        json_end = stderr_text.rfind("}") + 1
                        
                        if json_start == -1 or json_end == 0:
                            if res1.stderr:
                                stderr_text = res1.stderr.decode('gbk', errors='ignore')
                                json_start = stderr_text.rfind("{")
                                json_end = stderr_text.rfind("}") + 1
                                
                        if json_start == -1:
                            raise ValueError("未找到响度统计数据")
                            
                        stats = json.loads(stderr_text[json_start:json_end])
                        
                        loudnorm_filter = (
                            f"loudnorm=I={lufs_val}:TP=-1.0:LRA=11:"
                            f"measured_I={stats['input_i']}:"
                            f"measured_LRA={stats['input_lra']}:"
                            f"measured_TP={stats['input_tp']}:"
                            f"measured_thresh={stats['input_thresh']}:"
                            f"offset={stats['target_offset']}"
                        )
                        # 保持声道的完美混合与响度对齐
                        final_filter = f"{pan_filter},{loudnorm_filter}"
                        self.log(f"[*] 转换音频 [{i+1}/{total_tracks}] (双次线性均衡) -> {filename}")
                    except Exception as e:
                        self.log(f"[!] 扫描失败，降级为单次均衡: {e}")
                        final_filter = f"{pan_filter},loudnorm=I={lufs_val}:TP=-1.0:LRA=11" 
                else:
                    # 正常压制模式：应用声道设置 + 强力防破音压缩 + 抖动白噪
                    final_filter = f"{pan_filter},{base_compressor},{base_dither}"
                    self.log(f"[*] 转换音频 [{i+1}/{total_tracks}] (标准防破音模式) -> {filename}")
                    
                # 最终压制执行 (利用 -ac 1 完美复刻 N8PRO 的降轨逻辑兜底)
                cmd2 = [FFMPEG_EXE, "-y", "-i", wav_in, "-af", final_filter, "-ar", "49292", "-ac", "1", "-f", "u8", "-acodec", "pcm_u8", pcm_out]
                res2 = subprocess.run(cmd2, capture_output=True, text=True, errors='ignore', creationflags=CREATE_NO_WINDOW)
                
                if res2.returncode != 0:
                    self.log(f"[!] 转换失败！\n{res2.stderr}")
                    return
                
                # ==========================================
                # 真实总时长对齐 + 尾音完整保留 + 8192 字节对齐版
                # ==========================================
                size = os.path.getsize(pcm_out)
                RATE = 49292  # 基准码率

                # 1. 按向下取整计算显示总秒数，与标准播放器真实时长 100% 一致
                total_seconds = max(1, size // RATE)

                # 2. 预留最后 1 秒尾音播放窗口及 FIFO 预读缓冲，再做 8192 字节对齐
                target_sec_size = (total_seconds + 2) * RATE
                remainder = target_sec_size % 8192
                if remainder != 0:
                    final_aligned_size = target_sec_size + (8192 - remainder)
                else:
                    final_aligned_size = target_sec_size

                pad_size = final_aligned_size - size
                if pad_size > 0:
                    with open(pcm_out, "ab") as f: 
                        f.write(bytes([0x80] * pad_size))

                # 记录显示总秒数
                track_times.append(total_seconds)

            # ==========================================
            # ★ 极简化的 .inc 写入逻辑 (干掉冗余的 TrackBytes)
            # ==========================================
            self.log("[*] 生成精简版 track_times.inc...")
            with open(TRACK_TIMES_INC, "w") as f:
                f.write("TrackTimes:\n")
                if track_times: 
                    f.write("    dc.w " + ", ".join(str(t) for t in track_times) + "\n")
                f.write("    even\n")

            # =========================================================
            # Step 2: UI 与字库渲染 (生成 ui_data.inc)
            # =========================================================
            self.log("[*] 正在渲染中文字库与 UI 图块...")
            
            font_path = os.path.join(SRC_DIR, "font.ttf")
            if not os.path.exists(font_path): font_path = os.path.join(SRC_DIR, "font.otf")
                
            try: font_main = ImageFont.truetype(font_path, 16)
            except IOError:
                self.log(f"[警告] src 目录下找不到中文字体，将使用默认字体！")
                font_main = ImageFont.load_default()

            with open(UI_DATA_INC, "w", encoding="utf-8") as f:
                # 1. 静态背景
                img_bg = Image.new('L', (320, 224), color=0)
                draw = ImageDraw.Draw(img_bg)
                
                title_text = "MEGA EVERDRIVE PRO TF卡音频播放器"
                tw = int(font_main.getlength(title_text)) if hasattr(font_main, 'getlength') else 160
                draw.text(((320-tw)//2, 10), title_text, font=font_main, fill=255)
                draw.line((10, 35, 310, 35), fill=255, width=1)
                
                draw.text((16, 48), "艺术家", font=font_main, fill=255)
                draw.text((80, 48), ":", font=font_main, fill=255)     
                draw.text((16, 80), "当前曲目", font=font_main, fill=255)
                draw.text((80, 80), ":", font=font_main, fill=255)     
                
                draw.text((16, 112), "播放时长", font=font_main, fill=255)
                draw.text((80, 112), ":", font=font_main, fill=255)    
                draw.text((16, 144), "曲目编号", font=font_main, fill=255)
                draw.text((80, 144), ":", font=font_main, fill=255)    
                draw.text((184, 144), "播放状态:", font=font_main, fill=255)
                
                ctrl1 = "[+]切歌    [A]播放/暂停    [B]停止"
                w1 = int(font_main.getlength(ctrl1)) if hasattr(font_main, 'getlength') else 260
                draw.text(((320-w1)//2, 176), ctrl1, font=font_main, fill=255)
                
                draw.text((40, 200), "[C]", font=font_main, fill=255)
                draw.text((156, 200), "MADE BY YMLKING", font=font_main, fill=255)
                
                pixels = img_bg.load()
                tiles, tilemap = bytearray(32), []
                tile_dict, tile_idx = {tuple(bytearray(32)): 0}, 1
                
                for ty in range(28):
                    for tx in range(40):
                        block_data = bytearray(32)
                        for y in range(8):
                            for x in range(8):
                                if pixels[tx*8 + x, ty*8 + y] > 190:
                                    block_data[y * 4 + (x // 2)] |= (15 << 4) if x % 2 == 0 else 15
                        block_tuple = tuple(block_data)
                        if block_tuple not in tile_dict:
                            tile_dict[block_tuple] = tile_idx
                            tiles.extend(block_tuple)
                            tile_idx += 1
                        tilemap.append(tile_dict[block_tuple])
                
                f.write("UITiles:\n")
                for i in range(0, len(tiles), 4):
                    val = (tiles[i]<<24) | (tiles[i+1]<<16) | (tiles[i+2]<<8) | tiles[i+3]
                    f.write(f"    dc.l ${val:08X}\n")
                f.write("UITilesEnd:\n\n")
                f.write(f"UITiles_Len: dc.w {(len(tiles)//2)}\n\n")

                f.write("UIMap:\n")
                for i in range(0, len(tilemap), 8):
                    row = tilemap[i:i+8]
                    f.write("    dc.w " + ", ".join([f"${v:04X}" for v in row]) + "\n")
                f.write("UIMapEnd:\n\n")

                # 2. 数字字模
                f.write("UIDigits:\n")
                chars = "0123456789:/ "
                num_img = Image.new('L', (8, 16 * len(chars)), color=0)
                for i, char in enumerate(chars):
                    ImageDraw.Draw(num_img).text((0, i*16), char, font=font_main, fill=255)
                f.write(self.extract_tiles_to_asm(num_img, 0, 0, 1, 2 * len(chars)) + "\n")
                f.write("UIDigitsEnd:\n")
                f.write(f"UIDigits_Len: dc.w {len(chars) * 32}\n\n")

                # 3. 曲目 DMA
                f.write("TrackTextDict:\n")
                for i in range(len(self.tracks)):
                    f.write(f"    dc.l Track{i:02d}_TextTiles\n    dc.w 2688\n")   
                f.write("    even\n\n")

                for i, t in enumerate(self.tracks):
                    f.write(f"Track{i:02d}_TextTiles:\n")
                    img_temp = Image.new('L', (320, 224), color=0)
                    draw_temp = ImageDraw.Draw(img_temp)
                    draw_temp.text((0, 0), t['custom_artist'], font=font_main, fill=255)
                    draw_temp.text((0, 32), t['custom_name'], font=font_main, fill=255)
                    f.write(self.extract_tiles_to_asm(img_temp, 0, 0, 28, 6) + "\n")
                    f.write(f"Track{i:02d}_TextTilesEnd:\n\n")
                    
                # 4. 状态字典
                states = [("Play", "播放"), ("Pause", "暂停"), ("Idle", "待机")]
                f.write("StateTiles:\n")
                for _, state_text in states:
                    img_state = Image.new('L', (32, 16), color=0)
                    ImageDraw.Draw(img_state).text((0, 0), state_text, font=font_main, fill=255)
                    f.write(self.extract_tiles_to_asm(img_state, 0, 0, 4, 2) + "\n")
                f.write("StateTilesEnd:\n\nStateTiles_Len: dc.w 383\n\n")
                
                # 5. 模式字典
                modes = [("Norm", "顺序播放"), ("RptAll", "列表循环"), ("SglStp", "单曲播放"), ("SglRpt", "单曲循环"), ("Shuf", "随机播放")]
                f.write("ModeTiles:\n")
                for _, mode_text in modes:
                    img_mode = Image.new('L', (64, 16), color=0)
                    ImageDraw.Draw(img_mode).text((0, 0), mode_text, font=font_main, fill=255)
                    f.write(self.extract_tiles_to_asm(img_mode, 0, 0, 8, 2) + "\n")
                f.write("ModeTilesEnd:\n\nModeTiles_Len: dc.w 1279\n\n")

                # =====================================================
                # ★ 新增 6. 制式状态字典 (内置复古点阵，9字符对齐版)
                # =====================================================
                # =====================================================
                # ★ 新增 6. 制式状态字典 (内置复古点阵，13字符对齐版)
                # =====================================================
                pixel_font = {
                    '6': [0x3C, 0x66, 0x60, 0x7C, 0x66, 0x66, 0x3C, 0x00],
                    '8': [0x3C, 0x66, 0x66, 0x3C, 0x66, 0x66, 0x3C, 0x00],
                    'K': [0x66, 0x6C, 0x78, 0x70, 0x78, 0x6C, 0x66, 0x00],
                    'S': [0x3C, 0x66, 0x60, 0x3C, 0x06, 0x66, 0x3C, 0x00],
                    'Y': [0x66, 0x66, 0x66, 0x3C, 0x18, 0x18, 0x18, 0x00],
                    ':': [0x00, 0x18, 0x18, 0x00, 0x00, 0x18, 0x18, 0x00],
                    'N': [0x66, 0x76, 0x7E, 0x7E, 0x6E, 0x66, 0x66, 0x00],
                    'T': [0x7E, 0x18, 0x18, 0x18, 0x18, 0x18, 0x18, 0x00],
                    'C': [0x3C, 0x66, 0x60, 0x60, 0x60, 0x66, 0x3C, 0x00],
                    'P': [0x7C, 0x66, 0x66, 0x7C, 0x60, 0x60, 0x60, 0x00],
                    'A': [0x3C, 0x66, 0x66, 0x7E, 0x66, 0x66, 0x66, 0x00],
                    'L': [0x60, 0x60, 0x60, 0x60, 0x60, 0x60, 0x7E, 0x00],
                    ' ': [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
                }

                def char_to_asm(char):
                    lines = []
                    data = pixel_font.get(char, pixel_font[' '])
                    for row in data:
                        val = 0
                        for i in range(8):
                            if (row >> (7 - i)) & 1:
                                val |= (0xF << ((7 - i) * 4))
                        lines.append(f"    dc.l ${val:08X}")
                    return "\n".join(lines)

                # ★ 核心修改：前面追加 68K 并带半角空格，两组均对齐为 13 个字符
                regions = [("NTSC", "68K SYS: NTSC"), ("PAL", "68K SYS: PAL ")]
                f.write("SysRegionTiles:\n")
                
                for _, reg_text in regions:
                    for char in reg_text:
                        f.write(char_to_asm(char) + "\n")
                
                # ★ 核心修改：2列 * 13字 * 8行 * 2字/行 = 416字 (dbra使用 416 - 1 = 415)
                f.write("SysRegionTilesEnd:\n\nSysRegionTiles_Len: dc.w 415\n\n")

            # =========================================================
            # Step 3: 编译汇编代码
            # =========================================================
            self.log("[*] Step 2: 编译 68000 绞肉机主逻辑...")
            rel_rom_output = os.path.relpath(ROM_OUTPUT, SRC_DIR)
            res_68k = subprocess.run([ASM68K_EXE, "/p", "main.asm", f",{rel_rom_output}"], cwd=SRC_DIR, capture_output=True, text=True, errors='ignore', creationflags=CREATE_NO_WINDOW)
            if res_68k.returncode != 0: 
                self.log(f"[X] 68000 编译失败:\n{res_68k.stdout}\n{res_68k.stderr}")
                return

            if self.clean_temp_var.get():
                self.log("[*] 正在清理 src 目录编译临时文件...")
                for ext in [".p", ".log", ".h68", ".sym"]:
                    for f in os.listdir(SRC_DIR):
                        if f.endswith(ext):
                            try: os.remove(os.path.join(SRC_DIR, f))
                            except Exception: pass
                for asm_file in [UI_DATA_INC, CONFIG_INC, TRACK_TIMES_INC]:
                    if os.path.exists(asm_file):
                        try: os.remove(asm_file)
                        except Exception: pass

            self.log(f"\n[✔] 构建完美结束！生成物 (Album.bin 及所有 PCM) 已全部放入:\n{OUTPUT_DIR}")

        except Exception as e:
            self.log(f"[✘] 压制过程中出现未处理的异常:\n{e}")
        finally:
            self.after(0, lambda: self.set_ui_state("normal"))

if __name__ == "__main__":
    app = MegaDriveAlbumBuilder()
    app.mainloop()