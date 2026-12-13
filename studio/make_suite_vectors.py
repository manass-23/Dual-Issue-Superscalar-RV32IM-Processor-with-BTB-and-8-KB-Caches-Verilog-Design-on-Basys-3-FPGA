"""Generate deterministic self-checking RTL regression inputs from the independent ISS."""
from pathlib import Path
import tempfile
from studio import ROOT, SUITE, SUPPORTED, assemble

def main():
    vec=[len(SUITE)]; coverage=set()
    with tempfile.TemporaryDirectory() as td:
        for i,name in enumerate(SUITE):
            job=Path(td)/name
            ref,_=assemble((ROOT/'programs'/f'{name}.S').read_text(),job)
            words=[tuple(int(x,16) for x in line.split()) for line in (job/'words.txt').read_text().splitlines()]
            coverage.update(ref.executed_ops)
            vec.extend([len(words),ref.n,len(ref.expected_memory),int(name in ('wave_demo','bench_independent'))])
            for addr,data in words:vec.extend([addr,data])
            vec.extend(ref.x)
            for addr,data in ref.expected_memory.items():vec.extend([addr,data])
            print(f'{i+1:02}: {name}: {ref.n} retired, {len(ref.expected_memory)} data words (REFERENCE)')
    assert coverage==SUPPORTED,(SUPPORTED-coverage,coverage-SUPPORTED)
    assert len(vec)<8192
    vec.extend([0]*(8192-len(vec)))
    dst=ROOT/'project_1.srcs/sim_1/new/studio_suite.mem'
    dst.write_text(''.join(f'{v:08x}\n' for v in vec),encoding='ascii')
    print(f'RTL vectors generated for {len(SUITE)} cases; reference covers {len(coverage)}/{len(SUPPORTED)} implemented mnemonics.')

if __name__=='__main__':main()
