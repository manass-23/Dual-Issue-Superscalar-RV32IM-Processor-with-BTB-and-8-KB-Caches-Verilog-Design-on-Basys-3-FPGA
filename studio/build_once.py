"""Launch the one-time RTL validation and Vivado implementation using saved/detected launcher."""
import subprocess,sys
from pathlib import Path
from studio import ROOT, detect_vivado, valid_vivado, save_vivado, vivado_command
from make_suite_vectors import main as make_vectors

def main():
    v=detect_vivado()
    if not v:
        v=valid_vivado(input('Enter full path to Vivado bin/vivado.bat: '))
    if not v:raise RuntimeError('Valid Vivado launcher not found.')
    save_vivado(v); make_vectors()
    # Existing bitstream files are deliberately removed in this NEW project only.
    for f in ('basys3_top.bit','basys3_top.ltx'):
        (ROOT/'studio_build'/f).unlink(missing_ok=True)
    cmd=vivado_command(v,['-mode','batch','-nolog','-nojournal','-source',str(ROOT/'verify_and_build.tcl')])
    logpath=ROOT/'studio_build_console.log'
    with logpath.open('w',encoding='utf-8',buffering=1) as log:
        p=subprocess.Popen(cmd,cwd=ROOT,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,errors='replace')
        for line in p.stdout:
            print(line,end='',flush=True);log.write(line)
        rc=p.wait()
    print('Full build log:',logpath)
    if rc or not all((ROOT/'studio_build'/x).exists() for x in ('basys3_top.bit','basys3_top.ltx')):
        raise RuntimeError('Build or RTL verification failed. See log; old working project remains unchanged.')
    print('Build produced bitstream and debug probes. Review routed timing/DRC before programming.')
if __name__=='__main__':
    try:main()
    except Exception as e:print('BUILD FAILED:',e,file=sys.stderr);sys.exit(1)
