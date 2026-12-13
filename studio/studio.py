"""RISC-V FPGA Studio: local desktop UI. Hardware data only via Vivado JTAG."""
import csv, json, os, queue, re, shutil, subprocess, sys, threading, time
from datetime import datetime
from pathlib import Path
import tkinter as tk
from tkinter import ttk, filedialog, messagebox
from rvasm import assemble_text, build_image, R_TYPE, I_ARITH, SHIFT_I, LOADS, STORES, BRANCHES
from rviss import ISS, s32
ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / 'studio_build'
CLOCK_MHZ = 25
DEFAULT = (ROOT/'programs/wave_demo.S').read_text()
METRICS = [('perf_cycles','Clock cycles'),('perf_instret','Retired instructions'),('perf_dual','Dual-issue cycles'),('perf_issue','Issue cycles'),('perf_ldstall','Load-use stalls'),('perf_branch','Branches'),('perf_mispred','Mispredictions'),('perf_icmiss','I-cache misses'),('perf_dcmiss','D-cache misses'),('perf_membusy','Memory busy cycles'),('perf_exbusy','Divider busy cycles'),('perf_bubble','Bubble cycles'),('perf_dcwb','Cache write-backs')]
STAGES = ['ID A','ID B','EX A','EX B','MEM A','MEM B','WB A','WB B']
SIGNALS = ['dbg_issue_a','dbg_issue_b','dbg_stall','dbg_redirect','dbg_raw','dbg_rollback','dbg_hold_valid','dbg_adv','dbg_mem_busy','dbg_ex_busy','dbg_mispred','dbg_ret_a','dbg_ret_b','halted','mem_flushed']

# Saved once per project; the executable is never confused with a program image.
CONFIG = ROOT / 'studio_settings.json'

def valid_vivado(value):
    value = os.path.expandvars(str(value or '').strip().strip('"'))
    if not value:
        return None
    candidate = Path(shutil.which(value) or value).expanduser()
    if candidate.is_file() and candidate.name.lower() in ('vivado.bat', 'vivado.exe', 'vivado.cmd', 'vivado'):
        return str(candidate.resolve())
    return None

def save_vivado(path):
    try:
        CONFIG.write_text(json.dumps({'vivado': path}, indent=2), encoding='utf-8')
    except OSError:
        pass  # Read-only project directories still work for this session.

def detect_vivado():
    try:
        saved = valid_vivado(json.loads(CONFIG.read_text(encoding='utf-8')).get('vivado'))
        if saved: return saved
    except (OSError, ValueError, AttributeError):
        pass
    for value in (os.environ.get('VIVADO'), shutil.which('vivado.bat'), shutil.which('vivado')):
        found = valid_vivado(value)
        if found: return found
    xilinx = os.environ.get('XILINX_VIVADO')
    if xilinx:
        for name in ('vivado.bat','vivado'):
            found = valid_vivado(Path(xilinx)/'bin'/name)
            if found: return found
    if os.name == 'nt':
        # Check typical AMD/Xilinx installer layouts, including other local drives.
        roots = [Path(f'{letter}:/') for letter in 'CDEFGHIJKLMNOPQRSTUVWXYZ']
        base_names = ('Vivado', 'Xilinx', 'AMDDesignTools', 'AMD', 'Program Files/AMD', 'Program Files/Xilinx')
        candidates = []
        for drive in roots:
            for base in base_names:
                root = drive / base
                for pattern in ('Vivado/*/bin/vivado.bat', '*/Vivado/bin/vivado.bat', '*/Vivado/*/bin/vivado.bat', 'Vivado/bin/vivado.bat'):
                    try: candidates.extend(root.glob(pattern))
                    except OSError: pass
        # Prefer the exact project release; otherwise try newest version first.
        candidates.sort(key=lambda p: ('2025.2' in str(p), str(p)), reverse=True)
        for candidate in candidates:
            found = valid_vivado(candidate)
            if found: return found
    return ''

def vivado_command(executable, arguments):
    args = [executable, *map(str, arguments)]
    if os.name == 'nt' and Path(executable).suffix.lower() in ('.bat', '.cmd'):
        # cmd.exe requires outer quotes and an explicitly quoted batch path.
        # /v:off disables delayed expansion; reject metacharacters rather than
        # trying to execute an ambiguous shell command.
        if any(any(c in a for c in '&|<>^%!"\n\r') for a in args):
            raise ValueError('Use installation/project paths without shell metacharacters.')
        quoted = ' '.join('"'+a+'"' for a in args)
        return '"'+os.environ.get('COMSPEC','cmd.exe')+'" /d /v:off /s /c "'+quoted+'"'
    return args


SUITE = ['t01_alu','t02_forward','t03_loaduse','t04_memory','t05_branch','t06_jump','t07_muldiv','t08_halt','t09_pairs','t10_system','wave_demo','bench_independent','bench_dependent']
SUPPORTED = set(R_TYPE)|set(I_ARITH)|set(SHIFT_I)|set(LOADS)|set(STORES)|set(BRANCHES)|{'lui','auipc','jal','jalr','ecall','ebreak','fence','fence.i'}

def decode_mnemonic(word):
    op=word&127; f3=(word>>12)&7; f7=(word>>25)&127
    if op==0x33: return next((n for n,v in R_TYPE.items() if v==(f7,f3)), '?')
    if op==0x13:
        if f3 in (1,5): return next((n for n,v in SHIFT_I.items() if v==(f7,f3)), '?')
        return next((n for n,v in I_ARITH.items() if v==f3), '?')
    for opcode, table in ((3,LOADS),(0x23,STORES),(0x63,BRANCHES)):
        if op==opcode: return next((n for n,v in table.items() if v==f3), '?')
    if op==0x0f: return {0:'fence',1:'fence.i'}.get(f3,'?')
    if op==0x73: return {0x73:'ecall',0x100073:'ebreak'}.get(word,'?')
    return {0x37:'lui',0x17:'auipc',0x6f:'jal',0x67:'jalr'}.get(op,'?')

def expected_memory(asm,ref):
    # Every declared data word (including zero sentinels) and every reference store target.
    indices=set(range(asm.data_base//4,asm.data_base//4+len(asm.words('data'))))
    indices.update((addr&0xffff)//4 for addr,_,_ in ref.st)
    return {i:int.from_bytes(ref.dmem[4*i:4*i+4],'little') for i in sorted(indices)}

def read_memory(path):
    out={}
    for line in path.read_text().splitlines():
        a,v=line.split(); a=int(a,16); v=int(v,16)
        if a in out or not 0<=a<16384 or not 0<=v<=0xffffffff: raise ValueError('Invalid BRAM readback')
        out[a]=v
    return out

def memory_errors(actual,expected):
    return [f'BRAM[{i:04X}] actual={actual.get(i)} expected={v:08X}' for i,v in expected.items() if actual.get(i)!=v] + (['Unexpected BRAM readback addresses'] if set(actual)-set(expected) else [])

def collect_case(job,ref,mode):
    ds={}; issues=[]
    for m in (['dual','single'] if mode=='compare' else [mode]):
        try:
            d=read_result(job/f'{m}.txt'); ds[m]=d
            issues += [m+': '+x for x in compare_result(d,ref,m)]
            issues += [m+': '+x for x in memory_errors(read_memory(job/f'{m}_memory.txt'),ref.expected_memory)]
        except (OSError,ValueError,KeyError) as ex: issues.append(m+': incomplete hardware result: '+str(ex))
    return ds,issues

def retirement_trace(path,ref,listing):
    """Compare actual ILA WB retirement PCs against independent execution prefix."""
    if not path.exists(): return 'MISSING',set()
    try:
        with path.open(newline='',encoding='utf-8-sig') as f:
            cols=next(csv.reader(f))
        if any(find_col(cols,n) is None for n in ('dbg_stage','dbg_ret_a','dbg_ret_b','halted')):
            return 'UNREADABLE',set()
        rows=read_trace(path,listing); observed=[]
        for row in rows:
            events=set(row[-3].split())
            for signal,index in (('ret_a',9),('ret_b',10)):
                if signal in events:
                    observed.append(int(row[index].split(':',1)[0],16))
        expected=[pc for pc,_,_ in ref.ret]
        if observed != expected[:len(observed)]:return 'MISMATCH',set()
        if len(observed)==len(expected) and any('halted' in row[-3].split() for row in rows):status='COMPLETE'
        else:status='PREFIX' if observed else 'EMPTY'
        return status,{ref.pc_ops[pc] for pc in observed if pc in ref.pc_ops}
    except (ValueError,IndexError,OSError,StopIteration):return 'UNREADABLE',set()

def assemble(source, job):
    asm = assemble_text(source)
    words = build_image(asm)
    if len(words)>16384: raise ValueError('Program exceeds 64 KB')
    if not words: raise ValueError('No instructions')
    if not any(w in (0x100073,0x73) for w in asm.words('text')): raise ValueError('End your program with EBREAK (or ECALL).')
    # Functional oracle, not a timing model. Refuse nonhalting/unsupported programs in GUI.
    ref=ISS(words); ref.run(100000)
    if not ref.halted: raise ValueError('Reference did not halt within 100,000 instructions. Check loop termination.')
    if ref.illegal: raise ValueError(f'Reference encountered {ref.illegal} unsupported or illegal instructions.')
    ref.expected_memory=expected_memory(asm,ref)
    ref.pc_ops={pc:decode_mnemonic(words[pc//4]) for pc,_,_ in ref.ret if 0<=pc//4<len(words)}
    ref.executed_ops=set(ref.pc_ops.values())
    if '?' in ref.executed_ops: raise ValueError('Unsupported encoding in executed instructions.')
    job.mkdir(parents=True, exist_ok=True)
    (job/'program.S').write_text(source,encoding='utf-8')
    (job/'words.txt').write_text(''.join(f'{i:04x} {w & 0xffffffff:08x}\n' for i,w in enumerate(words) if w))
    (job/'program.mem').write_text(''.join(f'{w & 0xffffffff:08x}\n' for w in words+[0]*(16384-len(words))))
    listing={int(addr):str(src).strip() for addr,word,src in asm.listing}
    (job/'listing.txt').write_text(''.join(f'{addr:08x}  {word:08x}  {src}\n' for addr,word,src in asm.listing))
    (job/'memory_check.txt').write_text(''.join(f'{i:04x}\n' for i in ref.expected_memory))
    (job/'reference.json').write_text(json.dumps({'registers':ref.x,'retired':ref.n,'listing':listing,'expected_memory':ref.expected_memory,'reference_executed_ops':sorted(ref.executed_ops)},indent=2))
    return ref, listing

def read_result(path):
    d={k:int(v) for k,v in (line.split() for line in path.read_text().splitlines() if line.strip())}
    for k in [x[0] for x in METRICS]+['halted','mem_flushed','single_active','dbg_pc']+[f'x{i}' for i in range(32)]:
        if k not in d: raise ValueError('Missing result '+k)
    return d

def compare_result(d,ref,mode):
    mismatches=[f'x{i}: {d[f"x{i}"]:08X} != {v:08X}' for i,v in enumerate(ref.x) if d[f'x{i}']!=v]
    if d['perf_instret']!=ref.n: mismatches.append('Retired count differs from reference')
    if 'perf_cycles' in d and d['perf_cycles']<=0: mismatches.append('Invalid zero execution cycles')
    if 'perf_issue' in d and d['perf_dual']>d['perf_issue']: mismatches.append('Dual count exceeds issue count')
    if not d['halted'] or not d['mem_flushed']: mismatches.append('Halt / flush incomplete')
    if d['single_active'] != int(mode=='single'): mismatches.append('Issue mode mismatch')
    if mode=='single' and d['perf_dual']: mismatches.append('Single mode issued two instructions')
    return mismatches

def find_col(cols,name):
    aliases=[]
    for i,s in enumerate(cols):
        tail=s.strip().split('/')[-1]
        tail=re.sub(r'\[\d+(?::\d+)?\]$','',tail)
        if tail==name:return i
        # Vivado can append a numeric suffix to an exported probe name.
        if re.fullmatch(re.escape(name)+r'_\d+',tail):aliases.append(i)
    return aliases[0] if len(aliases)==1 else None

def read_trace(path,listing):
    with path.open(newline='',encoding='utf-8-sig') as fh: rows=list(csv.reader(fh))
    if not rows: return []
    header=rows[0]; pos={name:find_col(header,name) for name in ['dbg_stage','dbg_pc','dbg_fetch_valid','rst','dbg_forward','dbg_ex_results']+SIGNALS}
    # Actual Vivado CSV includes optional radix row. Decode by declared radix.
    radix=['HEX']*len(header); start=1
    if len(rows)>1 and ('radix' in rows[1][0].lower() or any(v.strip().upper() in ('HEX','BINARY','UNSIGNED','SIGNED') for v in rows[1])):
        radix=rows[1]; start=2
    if pos['dbg_stage'] is None: raise ValueError('dbg_stage not present in ILA CSV; see raw capture. Verify matching LTX.')
    def val(row,name):
        i=pos.get(name)
        if i is None or i>=len(row):return None
        v=row[i].strip().replace('_',''); rad=radix[i].strip().upper() if i<len(radix) else 'HEX'
        try:return int(v,2 if rad in ('BINARY','BIN') else 10 if rad in ('UNSIGNED','SIGNED','DECIMAL','DEC') else 16)
        except ValueError:return None
    def label(pc):return f'{pc:04X}: {listing.get(pc,"?")}'
    out=[]
    for i,row in enumerate(rows[start:]):
        packed=val(row,'dbg_stage'); pc=val(row,'dbg_pc'); valid=val(row,'dbg_fetch_valid')
        st=[]
        for j in range(8):
            rec=(packed>>(33*j))&((1<<33)-1) if packed is not None else 0
            st.append(label(rec&0xffffffff) if rec>>32 else '—')
        events=' '.join(n.removeprefix('dbg_') for n in SIGNALS if val(row,n)==1)
        fetch='—' if pc is None else label(pc) if valid and valid&1 else f'{pc:04X} (wait)'
        if pc is not None and valid and valid&2:fetch+=' + '+label((pc+4)&0xffffffff)
        fw=val(row,'dbg_forward'); ex=val(row,'dbg_ex_results'); names=['RF','XM-B','XM-A','WB-B','WB-A','?','?','?']
        fwstr=''; exstr=''
        if fw is not None:
            fwstr='; '.join(f'{"A" if j<2 else "B"}.rs{j%2+1}={names[(fw>>(3*j))&7]}' for j in range(4) if st[2+j//2]!='—')
        if ex is not None:
            exstr='; '.join(f'{"AB"[j]}={((ex>>(32*j))&0xffffffff):08X}' for j in range(2) if st[2+j]!='—')
        out.append((i, f'{i*40}', fetch, *st,events,fwstr,exstr))
    return out

def report_summary(timing,util):
    lines=[]
    m=re.search(r'^\s*WNS\(ns\).*?\n\s*[- ]+\n\s*([\d.\-]+)\s+([\d.\-]+)\s+(\d+)\s+\d+\s+([\d.\-]+)\s+([\d.\-]+)\s+(\d+)',timing,re.M)
    if m:lines += [f'WNS {m[1]} ns | TNS {m[2]} ns | setup failures {m[3]}',f'WHS {m[4]} ns | THS {m[5]} ns | hold failures {m[6]}']
    for key in ['Source','Destination','Data Path Delay','Logic Levels']:
        match=re.search(r'^\s*'+key+r':\s*(.*)$',timing,re.M)
        if match:lines.append(f'{key}: {match[1]}')
    for k in ['Slice LUTs','Slice Registers','Block RAM Tile','DSPs','Bonded IOB']:
        m=re.search(r'^\s*\|\s*'+re.escape(k)+r'\s*\|\s*(\d+)\s*\|.*?\|\s*([\d.]+)\s*\|\s*$',util,re.M)
        if m:lines.append(f'{k}: {m[1]} ({m[2]}%)')
    return '\n'.join(lines) or 'See raw reports below.'

class Studio(tk.Tk):
    BG = '#0b111a'
    PANEL = '#141d2a'
    INSET = '#0e1723'
    BORDER = '#27364a'
    TEXT = '#ecf3fc'
    MUTED = '#a5b6cc'
    ACCENT = '#74ddf6'
    ACTIVE = '#183649'
    EDITOR = '#0c1520'
    STRIPE = '#182231'
    OPCODES = SUPPORTED | {'la','li','mv','nop','j','jr','ret','call','tail','bnez','beqz','neg','not'}
    ASM_TOKEN = re.compile(r'#[^\n]*|\b[A-Za-z][\w.]*\b')
    TABS_SHORT = ('Registers','Performance','Trace','Timing','Code','Tests','Coverage','Help')

    def __init__(self):
        super().__init__()
        self.title('RISC-V FPGA Studio | Basys 3')
        self.geometry(f'{min(1440, self.winfo_screenwidth()-60)}x{min(860, self.winfo_screenheight()-95)}')
        self.minsize(960,630)
        self.q = queue.Queue()
        self.busy = False
        self.results = {}
        self.job = None
        self.listing = {}
        self.trace_key = None
        self.highlight_job = None
        self.gutter_job = None
        self.report_key = None
        self.configure(bg=self.BG)
        self.protocol('WM_DELETE_WINDOW', self.close_window)
        self.configure_theme()

        header = ttk.Frame(self, style='Panel.TFrame', padding=(18,12))
        header.pack(fill='x')
        top = ttk.Frame(header, style='Panel.TFrame')
        top.pack(fill='x', pady=(0,10))
        chip = tk.Canvas(top, width=34, height=34, bg=self.ACTIVE, highlightthickness=0)
        chip.create_rectangle(10,10,24,24,outline=self.ACCENT,width=1)
        chip.create_rectangle(14,14,20,20,fill=self.ACCENT,outline='')
        for pin in (13,20):
            chip.create_line(6,pin,10,pin,fill=self.ACCENT)
            chip.create_line(24,pin,28,pin,fill=self.ACCENT)
        chip.pack(side='left', padx=(0,9))
        ttk.Label(top,text='RISC-V FPGA Studio',style='Title.TLabel').pack(side='left')
        ttk.Label(top,text='RV32IM   /   Basys 3   /   25 MHz   /   JTAG · VIO · ILA',
                  style='PanelMuted.TLabel').pack(side='right')

        controls = ttk.Frame(header, style='Panel.TFrame')
        controls.pack(fill='x')
        self.vivado = tk.StringVar(value=detect_vivado())
        ttk.Label(controls,text='Vivado',style='PanelMuted.TLabel').pack(side='left',padx=(0,8))
        ttk.Entry(controls,textvariable=self.vivado,state='readonly',width=18).pack(side='left',fill='x',expand=True)
        ttk.Button(controls,text='Set Vivado…',command=lambda:self.choose(self.vivado)).pack(side='left',padx=(5,0))
        self.mode = tk.StringVar(value='compare')
        ttk.Combobox(controls,textvariable=self.mode,values=('compare','dual','single'),
                     state='readonly',width=8).pack(side='left',padx=6)
        self.runbtn = ttk.Button(controls,text='Run on FPGA',command=self.run,style='Run.TButton')
        self.runbtn.pack(side='left')
        self.suitebtn = ttk.Button(controls,text='Run all tests',command=lambda:self.run(suite=True))
        self.suitebtn.pack(side='left',padx=(6,0))

        body = ttk.Frame(self)
        body.pack(fill='both',expand=True,padx=16,pady=12)
        left = ttk.Frame(body,width=440)
        left.pack(side='left',fill='y',padx=(0,12))
        left.pack_propagate(False)
        right = ttk.Frame(body,width=450)
        right.pack(side='left',fill='both',expand=True)

        edit_panel = ttk.Frame(left,style='Card.TFrame',padding=11)
        edit_panel.pack(fill='both',expand=True)
        ttk.Label(edit_panel,text='Assembly editor',style='Section.TLabel').pack(anchor='w')
        bar = ttk.Frame(edit_panel,style='Panel.TFrame')
        bar.pack(fill='x',pady=(6,5))
        self.example = tk.StringVar(value='wave_demo')
        cb = ttk.Combobox(bar,textvariable=self.example,values=sorted(x.stem for x in (ROOT/'programs').glob('*.S')),
                          state='readonly',width=14)
        cb.pack(side='left',fill='x',expand=True)
        cb.bind('<<ComboboxSelected>>',lambda _:self.load_example())
        ttk.Button(bar,text='Open .S',command=self.open_asm).pack(side='right',padx=(6,0))
        ttk.Label(edit_panel,text='Edit instructions, then click Run on FPGA.',
                  style='PanelMuted.TLabel').pack(anchor='w',pady=(1,6))

        editframe = ttk.Frame(edit_panel,style='Inset.TFrame')
        editframe.pack(fill='both',expand=True)
        self.editor = self.make_text(editframe, size=11, undo=True, width=25, height=8, padx=7, pady=5)
        self.gutter = tk.Canvas(editframe,width=39,bg=self.INSET,highlightthickness=0)
        ey = ttk.Scrollbar(editframe,orient='vertical',command=self.editor.yview)
        ex = ttk.Scrollbar(editframe,orient='horizontal',command=self.editor.xview)
        ey.pack(side='right',fill='y')
        ex.pack(side='bottom',fill='x')
        self.gutter.pack(side='left',fill='y')
        self.editor.pack(fill='both',expand=True)
        self.editor.configure(yscrollcommand=lambda a,b:(ey.set(a,b),self.queue_gutter()),xscrollcommand=ex.set)
        self.editor.tag_configure('opcode',foreground=self.ACCENT)
        self.editor.tag_configure('register',foreground='#f7ba94')
        self.editor.tag_configure('comment',foreground='#8ea3bb')
        self.editor.bind('<<Modified>>',self.editor_modified)
        self.editor.bind('<Configure>',lambda _:self.queue_gutter())
        self.replace_source(DEFAULT)

        log_panel = ttk.Frame(left,style='Card.TFrame',padding=10)
        log_panel.pack(fill='x',pady=(9,0))
        ttk.Label(log_panel,text='Execution log',style='Section.TLabel').pack(anchor='w',pady=(0,5))
        self.log = self.make_text(log_panel,size=9,height=7,wrap='word',padx=7,pady=5)
        log_scroll = ttk.Scrollbar(log_panel,orient='vertical',command=self.log.yview)
        self.log.configure(yscrollcommand=log_scroll.set)
        log_scroll.pack(side='right',fill='y')
        self.log.pack(fill='x')
        self.log.tag_configure('verified',foreground='#76e2b4')
        self.log.tag_configure('failure',foreground='#ffc0c6')

        self.note = ttk.Notebook(right,width=420)
        self.note.pack(fill='both',expand=True)
        self.regs = self.tree('Registers',['Register','Dual hex','Single hex','Dual signed','Single signed','Reference'],[69,90,90,90,90,90])
        perf_panel = ttk.Frame(self.note,padding=(0,9,0,0))
        self.note.add(perf_panel,text='Performance')
        ttk.Label(perf_panel,text='Performance',style='Page.TLabel').pack(anchor='w',pady=(0,7))
        strip = ttk.Frame(perf_panel)
        strip.pack(fill='x',pady=(0,9))
        self.highlights = []
        for i,label in enumerate(('Speedup','Cycles saved','Execution time')):
            strip.columnconfigure(i,weight=1,uniform='card')
            highlighted = i == 0
            card = ttk.Frame(strip,style='Highlight.TFrame' if highlighted else 'Card.TFrame',padding=(12,8))
            card.grid(row=0,column=i,sticky='nsew',padx=(0,8 if i < 2 else 0))
            value = tk.StringVar(value='—')
            detail = tk.StringVar(value=' ')
            prefix = 'Highlight' if highlighted else 'Card'
            ttk.Label(card,text=label,style=f'{prefix}Caption.TLabel').pack(anchor='w')
            ttk.Label(card,textvariable=value,style=f'{prefix}Value.TLabel').pack(anchor='w',pady=(1,2))
            ttk.Label(card,textvariable=detail,style=f'{prefix}Caption.TLabel').pack(anchor='w')
            self.highlights.append((value,detail))
        self.perf = self.tree('Performance',['Metric','Dual issue','Single issue'],[250,96,96],parent=perf_panel,compact=True)
        self.trace = self.tree('Cycle trace',['Sample','ns','IF / fetch']+STAGES+['Events','Forwarding mux selects','EX result / address'],
                               [70,75,220]+[180]*8+[360,330,180])
        tf = self.trace.master
        self.tracemode = tk.StringVar(value='dual')
        ttk.Combobox(tf,textvariable=self.tracemode,values=('dual','single'),state='readonly',width=10).pack(
            side='top',anchor='w',pady=(0,5),before=tf.winfo_children()[0])
        self.tracemode.trace_add('write',lambda *_:self.show_trace())
        self.timing = self.texttab('Static timing / area')
        self.machine = self.texttab('Machine code')
        self.suite_tree = self.tree('All tests',['Program','Status','Dual cycles','Single cycles','Speedup','Memory words checked','ILA captures','Details'],
                                    [145,120,100,100,90,145,195,500])
        self.suite_tree.bind('<Double-1>',self.open_suite_case)
        self.coverage = self.texttab('Instruction coverage')
        self.details = self.texttab('How to interpret')
        self.details.insert('end','Hardware result: VIO reads actual registers and counters.\nReference: independent Python ISA simulator; only functional checking.\nCompare mode: same bitstream, same 25 MHz clock, same program and zero-filled memory; issue mode latched in reset. Single-issue is not a separate smaller synthesized processor.\nCycle trace: ILA first 1024 samples from reset release. ID A/B = accepted issue; EX/MEM/WB = valid stage occupants, which can be held by stalls. IF is fetch PC + valid words. A redirect can squash younger instructions. A RAW flag is a candidate dependency, not proof of a retired instruction. Retire pulses identify committed instructions. Forwarding mux selects are actual rs mux selections (may be unused for immediate or PC operands). EX result may be a load/store address, not loaded data. Labels are source listing lookups (no self-modifying code).\nSTA: routed netlist timing is not per-instruction latency. Reports apply to the exact debug build; critical path includes reset/control, not necessarily ALU.\nRun time = hardware cycle counter × 40 ns, excludes cache flush and JTAG overhead. Host elapsed time separately displayed.\nLong programs: counters/registers still measured; trace limited to first 1024 samples.\nPrograms must terminate and use aligned accesses. No privileged system, interrupts, CSR, FPU, atomics or self-modifying code.\n')
        self.details.config(state='disabled')
        self.tab_titles = tuple(self.note.tab(tab,'text') for tab in self.note.tabs())
        self.compact_tabs = False
        self.note.bind('<Configure>',self.fit_tabs)
        self.note.bind('<<NotebookTabChanged>>',self.tab_selected)
        body.bind('<Configure>',self.fit_workspace)
        self.note.select(self.perf.master.master)

        statusbar = ttk.Frame(self,style='Panel.TFrame',padding=(16,6))
        statusbar.pack(fill='x',side='bottom',before=body)
        self.status = tk.StringVar(value='Ready. Edit assembly and click Run on FPGA.' if self.vivado.get()
                                   else 'Vivado not found. Click Set Vivado once.')
        self.badge = tk.StringVar()
        self.badge_label = ttk.Label(statusbar,textvariable=self.badge,style='Status.TLabel',padding=(5,2))
        self.badge_label.pack(side='left')
        ttk.Label(statusbar,textvariable=self.status,style='Status.TLabel').pack(side='left',fill='x',expand=True)
        self.status.trace_add('write',self.update_status_badge)
        self.after(50,self.poll)

    def configure_theme(self):
        style = ttk.Style(self)
        style.theme_use('clam')
        style.configure('.',font=('Segoe UI',10),background=self.BG,foreground=self.TEXT,
                        bordercolor=self.BORDER,lightcolor=self.BORDER,darkcolor=self.BORDER,
                        troughcolor=self.INSET,focuscolor=self.ACCENT)
        style.configure('Panel.TFrame',background=self.PANEL)
        style.configure('Card.TFrame',background=self.PANEL,relief='solid',borderwidth=1)
        style.configure('Inset.TFrame',background=self.INSET)
        style.configure('Highlight.TFrame',background=self.ACTIVE,relief='solid',borderwidth=1)
        style.configure('Title.TLabel',background=self.PANEL,font=('Segoe UI',23,'bold'))
        style.configure('Section.TLabel',background=self.PANEL,font=('Segoe UI',12,'bold'))
        style.configure('Page.TLabel',font=('Segoe UI',16,'bold'))
        style.configure('PanelMuted.TLabel',background=self.PANEL,foreground=self.MUTED,font=('Segoe UI',9))
        for prefix,background,value_color in (('Card',self.PANEL,self.TEXT),('Highlight',self.ACTIVE,self.ACCENT)):
            style.configure(f'{prefix}Caption.TLabel',background=background,foreground=self.MUTED,font=('Segoe UI',9))
            style.configure(f'{prefix}Value.TLabel',background=background,foreground=value_color,font=('Segoe UI',21,'bold'))
        style.configure('TButton',padding=(9,5),background=self.PANEL,borderwidth=1)
        style.map('TButton',background=[('disabled',self.INSET),('active',self.ACTIVE)],
                  foreground=[('disabled',self.MUTED)])
        style.configure('Run.TButton',background=self.ACCENT,foreground='#092533',font=('Segoe UI',10,'bold'))
        style.map('Run.TButton',background=[('disabled',self.PANEL),('active','#a3eaff')],
                  foreground=[('disabled',self.MUTED),('!disabled','#092533')])
        for name in ('TEntry','TCombobox'):
            style.configure(name,background=self.INSET,fieldbackground=self.INSET,arrowcolor=self.ACCENT,padding=5)
            style.map(name,fieldbackground=[('readonly',self.INSET)],foreground=[('readonly',self.TEXT)],
                      selectbackground=[('readonly',self.ACTIVE)],selectforeground=[('readonly',self.TEXT)])
        self.option_add('*TCombobox*Listbox.background',self.INSET)
        self.option_add('*TCombobox*Listbox.foreground',self.TEXT)
        self.option_add('*TCombobox*Listbox.selectBackground',self.ACTIVE)
        style.configure('TNotebook',borderwidth=0,tabmargins=(0,0,0,2))
        style.configure('TNotebook.Tab',padding=(7,6),foreground=self.MUTED,font=('Segoe UI',9))
        style.map('TNotebook.Tab',background=[('selected',self.ACTIVE),('active',self.PANEL)],
                  foreground=[('selected',self.ACCENT)])
        style.configure('Treeview',background=self.PANEL,fieldbackground=self.PANEL,rowheight=23,borderwidth=1)
        style.configure('Performance.Treeview',rowheight=22)
        style.configure('Treeview.Heading',background=self.INSET,foreground=self.MUTED,
                        font=('Segoe UI',9,'bold'),padding=(6,4))
        style.map('Treeview',background=[('selected','#28516a')],foreground=[('selected',self.TEXT)])
        for orientation in ('Vertical','Horizontal'):
            style.configure(f'{orientation}.TScrollbar',background=self.BORDER,arrowcolor=self.MUTED,
                            borderwidth=0,arrowsize=10)
        style.configure('Status.TLabel',background=self.PANEL,foreground=self.MUTED)
        style.configure('StatusPass.TLabel',background='#123b32',foreground='#76e2b4',font=('Segoe UI',9,'bold'))
        style.configure('StatusFail.TLabel',background='#4a2833',foreground='#ffc0c6',font=('Segoe UI',9,'bold'))

    def make_text(self,parent,size=10,**options):
        options.setdefault('wrap','none')
        return tk.Text(parent,font=('Consolas',size),background=self.EDITOR,foreground=self.TEXT,
                       insertbackground=self.ACCENT,selectbackground='#28516a',selectforeground=self.TEXT,
                       relief='flat',borderwidth=0,highlightthickness=1,highlightbackground=self.BORDER,
                       highlightcolor=self.ACCENT,**options)

    def close_window(self):
        if self.busy:
            self.status.set('FPGA run in progress. The window can close when it finishes.')
            return
        self.destroy()

    def replace_source(self,source):
        self.editor.delete('1.0','end')
        self.editor.insert('1.0',source)
        self.editor.edit_reset()

    def editor_modified(self,_):
        if not self.editor.edit_modified():
            return
        self.editor.edit_modified(False)
        if self.highlight_job is not None:
            self.after_cancel(self.highlight_job)
        self.highlight_job = self.after(100,self.highlight_source)
        self.queue_gutter()

    def highlight_source(self):
        self.highlight_job = None
        for tag in ('opcode','register','comment'):
            self.editor.tag_remove(tag,'1.0','end')
        for match in self.ASM_TOKEN.finditer(self.editor.get('1.0','end-1c')):
            token = match.group().lower()
            if token.startswith('#'):
                tag = 'comment'
            elif re.fullmatch(r'x(?:[0-9]|[12][0-9]|3[01])',token):
                tag = 'register'
            elif token in self.OPCODES:
                tag = 'opcode'
            else:
                continue
            self.editor.tag_add(tag,f'1.0+{match.start()}c',f'1.0+{match.end()}c')

    def queue_gutter(self):
        if self.gutter_job is None:
            self.gutter_job = self.after_idle(self.draw_gutter)

    def draw_gutter(self):
        self.gutter_job = None
        self.gutter.delete('all')
        line = int(self.editor.index('@0,0').split('.')[0])
        last_line = int(self.editor.index('end-1c').split('.')[0])
        while line <= last_line:
            info = self.editor.dlineinfo(f'{line}.0')
            if info is None:
                break
            self.gutter.create_text(34,info[1]+info[3]/2,text=str(line),anchor='e',
                                    fill=self.MUTED,font=('Consolas',9))
            line += 1

    def fit_workspace(self,event):
        event.widget.winfo_children()[0].configure(width=max(310,min(520,int(event.width*.345))))

    def fit_tabs(self,event):
        compact = event.width < 880
        if compact != self.compact_tabs:
            for tab,title in zip(self.note.tabs(),self.TABS_SHORT if compact else self.tab_titles):
                self.note.tab(tab,text=title)
            self.compact_tabs = compact

    def tab_selected(self,_):
        selected = self.note.select()
        if selected == str(self.trace.master):
            self.show_trace()
        elif selected == str(self.timing.master):
            self.show_reports()

    def update_status_badge(self,*_):
        status = self.status.get()
        if status.startswith('PASS:'):
            self.badge.set('PASS')
            self.badge_label.configure(style='StatusPass.TLabel')
        elif status.startswith(('FAIL:','Run failed')):
            self.badge.set('FAIL')
            self.badge_label.configure(style='StatusFail.TLabel')
        else:
            self.badge.set('')
            self.badge_label.configure(style='Status.TLabel')

    def write_log(self,message):
        tag = 'verified' if message.startswith(('PASS:','dual ILA','single ILA')) and 'MISSING' not in message else (
              'failure' if message.startswith(('ERROR:','STUDIO ERROR:','FAIL:')) else '')
        self.log.insert('end',message,tag)

    def tree(self,title,cols,widths,parent=None,compact=False):
        frame = ttk.Frame(parent if parent is not None else self.note,padding=(0,3,0,0))
        if parent is None:
            self.note.add(frame,text=title)
        else:
            frame.pack(fill='both',expand=True)
        tree = ttk.Treeview(frame,columns=cols,show='headings',style='Performance.Treeview' if compact else 'Treeview')
        sy = ttk.Scrollbar(frame,orient='vertical',command=tree.yview)
        sx = ttk.Scrollbar(frame,orient='horizontal',command=tree.xview)
        tree.configure(yscrollcommand=sy.set,xscrollcommand=sx.set)
        sy.pack(side='right',fill='y')
        if not compact:
            sx.pack(side='bottom',fill='x')
        tree.pack(fill='both',expand=True)
        for i,(col,width) in enumerate(zip(cols,widths)):
            anchor = 'e' if compact and i else 'w'
            tree.heading(col,text=col,anchor=anchor)
            tree.column(col,width=width,minwidth=62 if compact else 20,stretch=compact,anchor=anchor)
        for tag,color in (('event','#403423'),('dual','#173b37'),('bad','#4a2833'),('stripe',self.STRIPE)):
            tree.tag_configure(tag,background=color)
        tree.tag_configure('emphasis',font=('Segoe UI',10,'bold'),foreground=self.ACCENT)
        return tree

    def texttab(self,title):
        frame = ttk.Frame(self.note,padding=(0,4,0,0))
        self.note.add(frame,text=title)
        text = self.make_text(frame,padx=8,pady=5)
        ys = ttk.Scrollbar(frame,orient='vertical',command=text.yview)
        xs = ttk.Scrollbar(frame,orient='horizontal',command=text.xview)
        text.configure(yscrollcommand=ys.set,xscrollcommand=xs.set)
        ys.pack(side='right',fill='y')
        xs.pack(side='bottom',fill='x')
        text.pack(fill='both',expand=True)
        return text
    def choose(self,var):
        path=filedialog.askopenfilename(title='Select installed Vivado launcher (not an assembly or HEX file)',filetypes=[('Vivado launcher','vivado.bat vivado.exe vivado.cmd vivado'),('All files','*')])
        if not path: return False
        found=valid_vivado(path)
        if not found:
            messagebox.showerror('Wrong file','Select the installed Vivado bin/vivado.bat (or vivado.exe), not a .hex, .mem, .S or .xpr file.')
            return False
        var.set(found); save_vivado(found); self.status.set('Vivado location saved. Ready to run.'); return True
    def open_asm(self):
        path = filedialog.askopenfilename(filetypes=[('Assembly','*.S *.s *.asm'),('All','*')])
        if path:
            try:
                self.replace_source(Path(path).read_text(encoding='utf-8-sig'))
            except (OSError,UnicodeError) as exc:
                messagebox.showerror('Could not open assembly',str(exc))

    def load_example(self):
        try:
            self.replace_source((ROOT/'programs'/f'{self.example.get()}.S').read_text())
        except (OSError,UnicodeError) as exc:
            messagebox.showerror('Could not open example',str(exc))

    def show_reports(self):
        names = ['timing.txt','utilization.txt','critical_paths.txt','drc.txt','power.txt']
        baseline = ROOT/'baseline_reports'
        paths = [BUILD/n for n in names] + [baseline/'timing.txt',baseline/'utilization.txt']
        stamp = tuple((p,p.stat().st_mtime_ns,p.stat().st_size) for p in paths if p.is_file())
        if stamp == self.report_key:
            return
        self.timing.delete('1.0','end')
        available = {p:p.read_text(errors='replace') for p,_,_ in stamp}
        if BUILD/'timing.txt' not in available:
            self.timing.insert('end','No current debug implementation reports. Run build_studio.tcl in Vivado first.\n')
        else:
            parts = ['CURRENT DEBUG BUILD — routed reports\n',
                     report_summary(available[BUILD/'timing.txt'],available.get(BUILD/'utilization.txt',''))]
            if baseline/'timing.txt' in available:
                parts.extend(('\n\nBASELINE (previous non-debug design, not current)\n',
                              report_summary(available[baseline/'timing.txt'],available.get(baseline/'utilization.txt',''))))
            for name in names:
                if BUILD/name in available:
                    parts.append(f'\n===== {name} =====\n{available[BUILD/name]}')
            self.timing.insert('end',''.join(parts))
        self.report_key = stamp

    def run(self,suite=False):
        if self.busy:return
        v=valid_vivado(self.vivado.get()) or detect_vivado()
        if not v:
            if not self.choose(self.vivado): return
            v=valid_vivado(self.vivado.get())
        if not v: return
        self.vivado.set(v); save_vivado(v)
        bit=BUILD/'basys3_top.bit';ltx=BUILD/'basys3_top.ltx'; timing=BUILD/'timing.txt';drc=BUILD/'drc.txt'
        if not all(p.exists() for p in [bit,ltx,timing,drc]):messagebox.showerror('Build required','Run build_studio.tcl in Vivado first. See START_HERE.txt.');return
        if 'All user specified timing constraints are met.' not in timing.read_text(errors='replace') or re.search(r'\|\s*(?:Critical Warning|Error)\s*\|',drc.read_text(errors='replace'),re.I):messagebox.showerror('Timing/DRC','Review current implementation timing and DRC before programming.');return
        self.busy=True;self.runbtn.state(['disabled']);self.suitebtn.state(['disabled']);self.results={};self.job=None
        self.trace_key = None
        self.update_highlights({},False)
        for tree in (self.regs,self.perf,self.trace,self.suite_tree):tree.delete(*tree.get_children())
        self.log.delete('1.0','end')
        self.machine.delete('1.0','end')
        self.status.set('Assembling and checking reference…')
        source = self.editor.get('1.0','end')
        mode = 'suite' if suite else self.mode.get()
        self.coverage.delete('1.0','end')
        job=ROOT/'studio_runs'/datetime.now().strftime('%Y%m%d_%H%M%S_%f')
        def worker():
            started=time.monotonic()
            try:
                cases={}
                if suite:
                    job.mkdir(parents=True,exist_ok=True)
                    for name in SUITE:
                        cases[name]=assemble((ROOT/'programs'/f'{name}.S').read_text(),job/name)
                    (job/'suite.txt').write_text('\n'.join(SUITE)+'\n')
                    self.q.put(('log',f'Prepared {len(cases)} tests; running both modes in one Vivado session.\n'))
                else:
                    ref,listing=assemble(source,job);self.q.put(('assembled',(job,ref,listing)))
                    self.q.put(('log','Reference: halted after '+str(ref.n)+' instructions. Starting Vivado JTAG.\n'))
                cmd=vivado_command(v,['-mode','batch','-nolog','-nojournal','-source',str(ROOT/'studio/hardware.tcl'),'-tclargs',str(bit),str(ltx),str(job),mode,'1'])
                last_error=''
                with (job/'vivado.log').open('w',encoding='utf-8',buffering=1) as log:
                    proc=subprocess.Popen(cmd,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,
                                          errors='replace',cwd=job,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
                    for line in proc.stdout:
                        log.write(line);log.flush();self.q.put(('log',line))
                        if line.startswith('STUDIO ERROR:') or (line.startswith('ERROR:') and not last_error):last_error=line.strip()
                    rc=proc.wait()
                if suite:
                    records=[]; plan=set(); passing=set(); observed={'dual':set(),'single':set()}
                    for name,(ref,listing) in cases.items():
                        sub=job/name; plan.update(ref.executed_ops)
                        ds,issues=collect_case(sub,ref,'compare')
                        traces={m:retirement_trace(sub/f'{m}.csv',ref,listing) for m in ('dual','single')}
                        if name in ('wave_demo','bench_independent') and 'dual' in ds and not ds['dual']['perf_dual']:issues.append('Expected nonzero dual-issue cycles')
                        for m,(trace_state,ops) in traces.items():
                            if trace_state=='MISMATCH':issues.append(m+': ILA retirement sequence differs from reference')
                        status='PASS' if not issues else 'FAIL' if len(ds)==2 and all((sub/f'{m}_memory.txt').exists() for m in ('dual','single')) else 'INCOMPLETE'
                        if status=='PASS':
                            passing.update(ref.executed_ops)
                            for m,(trace_state,ops) in traces.items():observed[m].update(ops)
                        dual=ds.get('dual',{}).get('perf_cycles');single=ds.get('single',{}).get('perf_cycles')
                        captures='/'.join(traces[m][0] for m in ('dual','single'))
                        records.append(dict(program=name,status=status,dual=dual,single=single,speedup=round(single/dual,3) if status=='PASS' and dual and single else None,memory_words=len(ref.expected_memory),captures=captures,details='; '.join(issues),reference_ops=sorted(ref.executed_ops)))
                    summary={'cases':records,'reference_planned':sorted(plan),'passing_case_reference_ops':sorted(passing),'observed_retirement_ops':{m:sorted(v) for m,v in observed.items()},'supported':sorted(SUPPORTED),'vivado_exit':rc,'error':last_error,'wall_seconds':round(time.monotonic()-started,2)}
                    (job/'suite_results.json').write_text(json.dumps(summary,indent=2))
                    self.q.put(('suite',(job,summary)))
                else:
                    if rc:raise RuntimeError(f'{last_error or "Vivado exited "+str(rc)}\nLog: {job / "vivado.log"}')
                    ds,issues=collect_case(job,ref,mode)
                    for m in ds:
                        state,_=retirement_trace(job/f'{m}.csv',ref,listing)
                        self.q.put(('log',f'{m} ILA retirement sequence: {state}\n'))
                        if state=='MISMATCH':issues.append(m+': ILA retirement sequence differs from reference')
                    if len(ds)!=(2 if mode=='compare' else 1):raise RuntimeError('; '.join(issues))
                    self.q.put(('result',(ds,ref,mode,time.monotonic()-started,issues)))
            except Exception as ex:self.q.put(('error',str(ex)))
        threading.Thread(target=worker,daemon=True).start()
    def poll(self):
        wrote_log = False
        deadline = time.monotonic() + .012
        while time.monotonic() < deadline:
            try:
                kind,obj = self.q.get_nowait()
            except queue.Empty:
                break
            if kind == 'log':
                self.write_log(obj)
                wrote_log = True
                if obj.startswith(('STUDIO TEST:','STUDIO: Preparing','STUDIO: Loaded')):
                    self.status.set(obj.strip().removeprefix('STUDIO: '))
            elif kind == 'assembled':
                self.job,self.ref,self.listing = obj
                self.machine.insert('end',(self.job/'listing.txt').read_text())
                self.status.set('Connecting to Vivado / JTAG…')
            elif kind == 'result':
                self.finish()
                self.render(*obj)
            elif kind == 'suite':
                self.finish()
                self.render_suite(*obj)
            elif kind == 'error':
                self.finish()
                self.status.set('Run failed. See Execution log.')
                self.write_log('ERROR: '+obj+'\n')
                wrote_log = True
                messagebox.showerror('Run failed',obj)
        if wrote_log:
            self.log.see('end')
        self.after(50,self.poll)

    def finish(self):
        self.busy = False
        self.runbtn.state(['!disabled'])
        self.suitebtn.state(['!disabled'])

    def update_highlights(self,results,verified):
        dual = results.get('dual',{}).get('perf_cycles')
        single = results.get('single',{}).get('perf_cycles')
        for value,detail in self.highlights:
            value.set('—')
            detail.set(' ')
        if dual and single and verified:
            self.highlights[0][0].set(f'{single/dual:.3f}×')
            self.highlights[0][1].set('Single / dual')
            self.highlights[1][0].set(str(single-dual))
            self.highlights[1][1].set(f'{dual:,} dual vs {single:,} single')
        cycles = dual if dual is not None else single
        if cycles is not None:
            self.highlights[2][0].set(f'{cycles/CLOCK_MHZ:.3f} µs')
            if dual is not None and single is not None:
                self.highlights[2][1].set(f'Dual · {single/CLOCK_MHZ:.3f} µs single')
            else:
                self.highlights[2][1].set('Dual' if dual is not None else 'Single')

    def add_perf_row(self,values,emphasized=False):
        tags = ('stripe',) if self.last_perf_row is not None and (self.perf.index(self.last_perf_row)+1) % 2 else ()
        if emphasized:
            tags += ('emphasis',)
        self.last_perf_row = self.perf.insert('','end',values=values,tags=tags)

    def render(self,ds,ref,mode,wall,errors):
        self.results=ds
        self.last_perf_row = None
        self.update_highlights(ds,not errors)
        for i,r in enumerate(ref.x):
            a=ds.get('dual',{}).get(f'x{i}');b=ds.get('single',{}).get(f'x{i}'); hx=lambda v:'—' if v is None else f'{v:08X}';sg=lambda v:'—' if v is None else s32(v);self.regs.insert('','end',values=(f'x{i}',hx(a),hx(b),sg(a),sg(b),hx(r)),tags=('bad',) if any(v is not None and v!=r for v in (a,b)) else ())
        def metric(d,k):return d.get(k,'—')
        for k,label in METRICS:self.add_perf_row((label,metric(ds.get('dual',{}),k),metric(ds.get('single',{}),k)),k=='perf_cycles')
        for label,fun in [('CPI',lambda d:d['perf_cycles']/d['perf_instret']),('IPC',lambda d:d['perf_instret']/d['perf_cycles']),('Execution time (µs)',lambda d:d['perf_cycles']/CLOCK_MHZ),('Dual share of issue cycles (%)',lambda d:100*d['perf_dual']/d['perf_issue'])]:
            def fmt(d):
                try:return f'{fun(d):.3f}'
                except (ZeroDivisionError,KeyError):return '—'
            self.add_perf_row((label,fmt(ds.get('dual',{})),fmt(ds.get('single',{}))))
        if len(ds)==2 and ds['dual']['perf_cycles'] and not errors:
            speed=ds['single']['perf_cycles']/ds['dual']['perf_cycles']
            saved=ds['single']['perf_cycles']-ds['dual']['perf_cycles']
            self.add_perf_row(('Speedup (single / dual)',f'{speed:.3f}×','baseline'),True)
            self.add_perf_row(('Cycles saved',saved,'0'),True)
        self.note.select(self.perf.master.master);self.tracemode.set('dual' if 'dual' in ds else 'single');summary='PASS: registers, retirement, issue mode and selected BRAM words match reference' if not errors else 'FAIL: '+ '; '.join(errors);self.status.set(summary+f' | Host elapsed {wall:.2f} s | {self.job.name}');self.log.insert('end','\n');self.write_log(summary+'\n');self.log.see('end')
        (self.job/'verification.txt').write_text(summary+'\n')
        self.coverage.insert('end','Reference-executed instruction types (not an exhaustive hardware retirement trace):\n'+', '.join(sorted(ref.executed_ops)))
    def render_suite(self,job,summary):
        self.job=None; self.suite_root=job; self.suite_summary=summary
        for r in summary['cases']:
            self.suite_tree.insert('','end',values=(r['program'],r['status'],r['dual'] if r['dual'] is not None else '—',r['single'] if r['single'] is not None else '—',r['speedup'] if r['speedup'] is not None else '—',r['memory_words'] if r['status']=='PASS' else '—',r['captures'],r['details']),tags=('dual',) if r['status']=='PASS' else ('bad',))
        passed=sum(r['status']=='PASS' for r in summary['cases'])
        self.coverage.insert('end',f"Passing cases: {passed}/{len(summary['cases'])}\n\nReference instruction types in passing cases (not a hardware retire-by-retire coverage proof):\n")
        supported=set(summary['supported']); passing=set(summary['passing_case_reference_ops']); planned=set(summary['reference_planned'])
        for op in sorted(supported):
            self.coverage.insert('end',f"{op:9s}  {'PASSING CASE' if op in passing else 'NOT VERIFIED' if op in planned else 'NOT EXERCISED'}\n")
        for m,ops in summary['observed_retirement_ops'].items():
            seen=set(ops)&supported
            self.coverage.insert('end',f"\nActual ILA-observed retirement in passing {m} cases: {len(seen)}/{len(supported)}\nMissing: {', '.join(sorted(supported-seen)) or 'none'}\n")
        self.coverage.insert('end',f"\n{len(passing & supported)}/{len(supported)} supported mnemonics exercised by passing cases.\nRaw results: {job}\n{summary['error']}\n")
        self.status.set(f'Suite: {passed}/{len(summary["cases"])} functional case pairs passed | see All tests and Instruction coverage')
        self.note.select(self.suite_tree.master)
        self.log.insert('end',f'\nSuite results: {job / "suite_results.json"}\n');self.log.see('end')
    def open_suite_case(self,event=None):
        if self.busy or not hasattr(self,'suite_root'):return
        sel=self.suite_tree.selection()
        if not sel:return
        name=self.suite_tree.item(sel[0],'values')[0]; job=self.suite_root/name
        try:
            ref,listing=assemble((job/'program.S').read_text(),job)
            ds,issues=collect_case(job,ref,'compare')
            if not ds:raise ValueError('No completed hardware data for this case.')
            for m in ds:
                state,_=retirement_trace(job/f'{m}.csv',ref,listing)
                if state=='MISMATCH':issues.append(m+': ILA retirement sequence differs from reference')
            self.job=job;self.listing=listing;self.trace_key=None
            for tree in (self.regs,self.perf,self.trace):tree.delete(*tree.get_children())
            self.machine.delete('1.0','end');self.machine.insert('end',(job/'listing.txt').read_text())
            self.render(ds,ref,'compare',0,issues)
        except (ValueError,OSError,KeyError) as ex:messagebox.showerror('Case unavailable',str(ex))
    def show_trace(self):
        if self.note.select() != str(self.trace.master) or self.busy or not self.job:
            return
        mode = self.tracemode.get()
        path = self.job/f'{mode}.csv'
        if self.trace_key == path:
            return
        self.trace.delete(*self.trace.get_children())
        self.trace_key = path
        if not path.exists():
            return
        try:
            for row in read_trace(path,self.listing):self.trace.insert('','end',values=row,tags=('dual',) if 'issue_b' in row[-3] else ('event',) if any(x in row[-3] for x in ['stall','redirect','raw','busy']) else ())
        except Exception as ex:self.log.insert('end',f'\nTrace decode: {ex}. Raw file: {path}\n')

if __name__=='__main__':Studio().mainloop()
