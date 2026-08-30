#!/usr/bin/env python3
"""Analyze DZLOG desire-logger output from a Dota bot match console log.

The bots emit one line per second per bot (see bots/FunLib/debug_desire_log.lua):

  [DZLOG t=1723.4 team=3 sniper] alive=true mode=RETREAT des=0.92 hp=0.38 atk=lina || coord=DISENGAGE lane=nil ganktgt=-

This turns those lines into direct answers to the open questions from the branch
review (docs/BRANCH_REVIEW_EHA.md):

  R10  When the coordinator says DISENGAGE, do bots actually RETREAT (or keep ATTACKing)?
  R2   Does coordination fall to IDLE the instant a hero dies?
  R1/R8  During fights, do bots converge on one attack target?
  Rosh When ShouldRoshan fires, do bots group into ROSHAN together?

Usage:
  python3 tools/analyze_desire_log.py console.1234.log
  cat console.*.log | python3 tools/analyze_desire_log.py
"""

import sys
import re
from collections import defaultdict, Counter

LINE = re.compile(
    r'\[DZLOG t=(?P<t>[\d.]+) team=(?P<team>\d+) (?P<hero>[^\]]+)\] '
    r'alive=(?P<alive>\w+) mode=(?P<mode>\S+) des=(?P<des>[\d.]+) hp=(?P<hp>[\d.]+) '
    r'atk=(?P<atk>\S+) \|\| coord=(?P<coord>\S+) lane=(?P<lane>\S+) ganktgt=(?P<ganktgt>\S+)'
)


def parse(lines):
    rows = []
    for ln in lines:
        m = LINE.search(ln)
        if not m:
            continue
        d = m.groupdict()
        rows.append({
            't': float(d['t']),
            'team': int(d['team']),
            'hero': d['hero'],
            'alive': d['alive'] == 'true',
            'mode': d['mode'],
            'des': float(d['des']),
            'hp': float(d['hp']),
            'atk': d['atk'],
            'coord': d['coord'],
        })
    return rows


def snapshots(rows):
    """Group rows into per-team, per-second snapshots (bots log ~simultaneously)."""
    buckets = defaultdict(list)
    for r in rows:
        buckets[(r['team'], int(r['t']))].append(r)
    return buckets


def pct(n, d):
    return f'{100.0 * n / d:.0f}%' if d else 'n/a'


def r10_disengage(rows):
    print('== R10: during coord=DISENGAGE, what are alive bots doing? ==')
    alive = [r for r in rows if r['alive'] and r['coord'] == 'DISENGAGE']
    if not alive:
        print('  (no DISENGAGE samples)\n')
        return
    modes = Counter(r['mode'] for r in alive)
    total = len(alive)
    retreat = modes.get('RETREAT', 0)
    attack = modes.get('ATTACK', 0)
    print(f'  samples={total}  RETREAT={pct(retreat, total)}  ATTACK={pct(attack, total)}')
    print(f'  full mode mix: {dict(modes.most_common())}')
    verdict = 'GOOD (bots pull out)' if retreat >= total * 0.6 else \
              'WEAK (many keep attacking -> R10 floor may need raising)'
    print(f'  verdict: {verdict}\n')


def r2_death_continuity(rows):
    print('== R2: does coordination survive a hero death? ==')
    per = defaultdict(list)  # (team,hero) -> [(t, alive, coord)]
    for r in sorted(rows, key=lambda r: r['t']):
        per[(r['team'], r['hero'])].append((r['t'], r['alive'], r['coord']))
    # coord phase per (team, second), taken from any bot in that snapshot
    coord_at = {}
    for (team, sec), rs in snapshots(rows).items():
        coord_at[(team, sec)] = Counter(x['coord'] for x in rs).most_common(1)[0][0]
    deaths = idle_after = 0
    for (team, hero), seq in per.items():
        for i in range(1, len(seq)):
            if seq[i-1][1] and not seq[i][1]:  # alive -> dead
                deaths += 1
                after = coord_at.get((team, int(seq[i][0]) + 1)) or coord_at.get((team, int(seq[i][0])))
                if after == 'IDLE':
                    idle_after += 1
    if not deaths:
        print('  (no death transitions captured)\n')
        return
    print(f'  deaths observed={deaths}  coord=IDLE right after={idle_after} ({pct(idle_after, deaths)})')
    verdict = 'GOOD (coordination usually persists)' if idle_after <= deaths * 0.4 else \
              'CHECK (coordination often drops on a death -> R2 4-man gate)'
    print(f'  verdict: {verdict}\n')


def focus_convergence(rows):
    print('== R1/R8: attack-target convergence during fights ==')
    concentrations = []
    for (team, sec), rs in snapshots(rows).items():
        attacking = [r['atk'] for r in rs if r['alive'] and r['atk'] != '-']
        if len(attacking) >= 3:  # only meaningful when >=3 bots are fighting
            top = Counter(attacking).most_common(1)[0][1]
            concentrations.append(top / len(attacking))
    if not concentrations:
        print('  (no multi-bot fight snapshots)\n')
        return
    avg = sum(concentrations) / len(concentrations)
    print(f'  fight snapshots={len(concentrations)}  avg focus concentration={avg:.0%}')
    print('  (1.00 = all attackers on one hero; ~0.4 = scattered)')
    verdict = 'GOOD (tight focus)' if avg >= 0.7 else \
              'SOFT (spread targets -> raise ally-attacking weight / seed a primary)'
    print(f'  verdict: {verdict}\n')


def roshan_grouping(rows):
    print('== Roshan: do bots group into ROSHAN together? ==')
    roshan_snaps = []
    for (team, sec), rs in snapshots(rows).items():
        n = sum(1 for r in rs if r['alive'] and r['mode'] == 'ROSHAN')
        if n > 0:
            roshan_snaps.append(n)
    if not roshan_snaps:
        print('  (no ROSHAN samples -- ShouldRoshan never fired, or Rosh never taken)\n')
        return
    print(f'  seconds with >=1 bot in ROSHAN={len(roshan_snaps)}  '
          f'avg bots grouped={sum(roshan_snaps)/len(roshan_snaps):.1f}  max={max(roshan_snaps)}')
    print()


def overview(rows):
    teams = sorted({r['team'] for r in rows})
    tmin = min(r['t'] for r in rows)
    tmax = max(r['t'] for r in rows)
    print(f'== overview ==\n  rows={len(rows)}  teams={teams}  '
          f't={tmin:.0f}..{tmax:.0f}s ({(tmax-tmin)/60:.1f} min)')
    for team in teams:
        tr = [r for r in rows if r['team'] == team]
        coord = Counter(r['coord'] for r in tr)
        print(f'  team {team} coord phase mix: {dict(coord.most_common())}')
    print()


def main():
    src = open(sys.argv[1]) if len(sys.argv) > 1 else sys.stdin
    rows = parse(src)
    if not rows:
        print('No DZLOG lines found. Is the logger ENABLED and did the match run past 20 min?')
        return
    overview(rows)
    r10_disengage(rows)
    r2_death_continuity(rows)
    focus_convergence(rows)
    roshan_grouping(rows)


if __name__ == '__main__':
    main()
