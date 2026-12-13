"""Offline checks only: no simulated hardware values are displayed by Studio."""
from pathlib import Path
import tempfile,csv
import tkinter
from studio import ROOT,assemble,read_trace,compare_result,read_memory,memory_errors,find_col


def check_unsigned_words(job):
    source = (ROOT/'programs/wave_demo.S').read_text()
    source = source.replace('    ebreak', '    lw x14, 8(x10)\n    lw x15, 12(x10)\n    ebreak')
    ref, _ = assemble(source + '\n.word 0x80000000, 0xffffffff\n', job)
    assert ref.x[14:16] == [0x80000000, 0xffffffff]
    words = (job/'words.txt').read_text().splitlines()
    assert {'000d fff58593', '0802 80000000', '0803 ffffffff'} <= set(words)
    memory = job/'memory.txt'
    memory.write_text(''.join(f'{addr:04x} {word:08x}\n' for addr, word in ref.expected_memory.items()))
    assert not memory_errors(read_memory(memory), ref.expected_memory)

    tcl = tkinter.Tcl()
    # Load the bridge procedures without launching Hardware Manager.
    bridge = Path(__file__).with_name('hardware.tcl').read_text()
    tcl.eval(bridge.split('\nif {[catch {main}', 1)[0])
    tcl.eval('''
        set vio mock
        array set outs {vio_load_data data vio_load_addr addr vio_load_req req}
        array set ins {loader_rdata data dbg_reg_data data}
        array set widths {data 32 addr 14 req 1}
        array set outputs {data 80000000 addr 0000 req 0}
        proc get_property {property probe} {
            global widths outputs
            if {$property eq "PROBE_PORT_BIT_COUNT"} {return $widths($probe)}
            return $outputs($probe)
        }
        proc set_property {property value probe} {set ::outputs($probe) $value}
        proc refresh_hw_vio {args} {}
        proc commit_hw_vio {vio} {}
        setv vio_load_req 1
    ''')
    assert tcl.getvar('outputs(data)') == '80000000'
    for word in ('80000000', 'ffffffff', 'fff58593'):
        unsigned = int(word, 16)
        assert int(tcl.call('hexnum', word)) == unsigned
        tcl.call('setv', 'vio_load_data', unsigned)
        assert tcl.getvar('outputs(data)') == word.upper()
        for probe in ('loader_rdata', 'dbg_reg_data'):
            assert int(tcl.call('readv', probe)) == unsigned
    for probe, value in (('vio_load_req', 2), ('vio_load_addr', 16384), ('vio_load_data', 1 << 32)):
        assert tcl.eval(f'catch {{setv {probe} {value}}} message') == '1'
        assert tcl.getvar('message').startswith('Value outside probe width:')

def main():
    with tempfile.TemporaryDirectory() as td:
        p=Path(td); ref,listing=assemble((ROOT/'programs/wave_demo.S').read_text(),p)
        assert ref.n==22 and ref.x[13]==47 and ref.x[12]==35
        assert len((p/'program.mem').read_text().splitlines())==16384
        assert '0800 00000064' in (p/'words.txt').read_text()
        d={f'x{i}':v for i,v in enumerate(ref.x)};d.update(perf_instret=22,halted=1,mem_flushed=1,single_active=0,perf_dual=6)
        assert not compare_result(d,ref,'dual');d['x13']=48;assert compare_result(d,ref,'dual')
        # Synthetic CSV parser fixture only, not evidence of hardware execution.
        record=((1<<32)|8) | (((1<<32)|12)<<33)
        path=p/'fixture.csv'
        with path.open('w',newline='') as fh:
            w=csv.writer(fh);w.writerow(['Sample in Buffer','dbg_pc[31:0]','dbg_fetch_valid[1:0]','dbg_stage[263:0]','dbg_issue_a','dbg_issue_b','dbg_forward[11:0]','dbg_ex_results[63:0]']);w.writerow(['Radix','HEX','HEX','HEX','HEX','HEX','HEX','HEX']);w.writerow(['0','8','3',f'{record:x}','1','1','0','0'])
        row=read_trace(path,listing)[0];assert '0008:' in row[3] and '000C:' in row[4] and 'issue_b' in row[-3]
        assert find_col(['dbg_pc_1[31:0]'], 'dbg_pc') == 0
        assert find_col(['halted_1', 'halted'], 'halted') == 1
        assert find_col(['halted_1', 'halted_2'], 'halted') is None
        for name in ('bench_independent','bench_dependent','bench_fib','t07_muldiv'):
            a,l=assemble((ROOT/f'programs/{name}.S').read_text(),p);assert a.halted;print(name,a.n,'retired (reference)')
        check_unsigned_words(p)
    print('OFFLINE SELFTEST PASS: assembler, reference, image, verification, trace parser, unsigned VIO words.')
if __name__=='__main__':main()
