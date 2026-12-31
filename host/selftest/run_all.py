#!/usr/bin/env python3
"""依次跑全部自测脚本，汇总结果。用法：python3 run_all.py（先在 Mac 上 ./build.sh）。"""
import subprocess, sys, os, re

HERE = os.path.dirname(os.path.abspath(__file__))
STEPS = ["step1_transport.py", "step2_session.py", "step3_input.py", "step4_actions_panels.py"]

total_ok = total = 0
failed = []
for s in STEPS:
    p = subprocess.run([sys.executable, os.path.join(HERE, s)], capture_output=True, text=True, timeout=600, cwd=HERE)
    out = p.stdout + p.stderr
    m = re.search(r"\[(\w+)\] (\d+)/(\d+) passed", out)
    if m:
        total_ok += int(m.group(2)); total += int(m.group(3))
        print(m.group(0))
    else:
        total += 1  # 崩溃至少算一条失败，别让 TOTAL 看起来全过
        print(f"[{s}] crashed:\n{out[-2000:]}")
    if p.returncode != 0:
        failed.append(s)
        print("\n".join(l for l in out.splitlines() if "FAIL" in l))
print(f"TOTAL {total_ok}/{total}" + (f"  失败脚本: {failed}" if failed else ""))
sys.exit(1 if failed else 0)
