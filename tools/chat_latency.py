"""Read-only CloudBase session latency report. Requires an authenticated tcb CLI.

Run python3 tools/chat_latency.py --env-id ENV --hours 168
Only aggregate results go to stdout. No chat payloads or credentials are queried.
"""
import argparse
from bisect import bisect_left, bisect_right
from collections import Counter
from datetime import datetime, timedelta, timezone
import json
import math
import os
import subprocess

CST = timezone(timedelta(hours=8))
LIMIT = 5000
SLOW_MS = 1500
ACCESS = """logType:accesslog | select startAt,timeCost,statusCode,
 case when path like '%/owner/sessions' then 1 else 0 end as sessions
 from log where matchedPath='/terminal-chat'"""
FUNCTION = 'function_name:"terminal-chat-service" AND src:system | '
INVOKES = FUNCTION + """select request_id,container_id,start_time,function_invoke_end_time,duration
 from log where status_code!=202 and duration>0 and retry_num=0 and request_source='TCB_GW'
 group by request_id,container_id,start_time,function_invoke_end_time,duration"""
INIT = FUNCTION + """select request_id,regexp_extract(log,'Coldstart: ([0-9]+)ms',1) as cold_ms
 from log where log like 'Init Report%Coldstart%'"""
STAGES = """function_name:"terminal-chat-service" AND src:app | select request_id,
 regexp_extract(log,'(create_store|list_sessions)_ms=',1) as stage,
 regexp_extract(log,'_ms=([0-9]+)',1) as elapsed
 from log where log like '%[terminal-chat-latency]%_ms=%'"""


def search(env_id, interval, query):
    proc = subprocess.run(
        ['tcb', 'logs', 'search', '-e', env_id, '-t', interval, '-q',
         f'{query} limit {LIMIT}', '--json'],
        env={**os.environ, 'TZ': 'Asia/Shanghai'}, capture_output=True, timeout=60)
    if proc.returncode:
        raise SystemExit('CloudBase log query failed. Check tcb login and environment access.')
    data = json.loads(proc.stdout)['data']['LogResults']
    records = data['AnalysisRecords']
    if not data['ListOver'] or len(records) >= LIMIT:
        raise SystemExit('Possibly truncated results. Use a shorter interval.')
    return [json.loads(r) for r in records]


def stats(values):
    data = sorted(values)
    if not data:
        return {'n': 0}
    quantiles = {f'p{p}': data[math.ceil(p * len(data) / 100) - 1] for p in (50, 95, 99)}
    return dict(n=len(data), **quantiles, max=data[-1], over1500=sum(v > SLOW_MS for v in data))


def gateway_ms(value):
    # This environment emits Beijing wall clock values with a literal Z.
    stamp = datetime.fromisoformat(value.rstrip('Z')).replace(tzinfo=CST)
    return round(stamp.timestamp() * 1000)


def analyze(access, functions, init, stages=()):
    times = {(r['request_id'], r['stage']): int(r['elapsed']) for r in stages}
    cold = {r['request_id']: int(r['cold_ms']) for r in init}
    ordered = sorted(functions, key=lambda f: f['start_time'])
    starts = [f['start_time'] for f in ordered]
    first = {}
    for f in ordered:
        if f.get('container_id'):
            first.setdefault(f['container_id'], f['start_time'])
    statuses = Counter()
    totals, pairs = [], []
    uses = Counter()
    # Gateway and function IDs differ. Require a unique contained invocation,
    # including across routes. Keep generous return gaps out of the main analysis.
    for row in access:
        start = gateway_ms(row['startAt'])
        end = start + row['timeCost']
        candidates = [f for f in ordered[bisect_left(starts, start-5):bisect_right(starts, end+5)]
                      if f['function_invoke_end_time'] <= end + 5]
        uses.update(f['request_id'] for f in candidates)
        if not int(row['sessions']):
            continue
        statuses[str(row['statusCode'])] += 1
        if row['statusCode'] != 200:
            continue
        totals.append(row['timeCost'])
        if len(candidates) == 1:
            pairs.append((start, end, candidates[0]))

    groups = {'cold': [], 'reused': [], 'unknown': []}
    late_returns = []
    for start, end, f in pairs:
        key = f['request_id']
        if uses[key] != 1:
            continue
        gap = end - f['function_invoke_end_time']
        if gap > 200:
            late_returns.append(gap)
            continue
        group = 'unknown'
        if key in cold:
            group = 'cold'
        elif f['start_time'] > first.get(f.get('container_id'), f['start_time']):
            group = 'reused'
        groups[group].append(dict(total=end-start, before=f['start_time']-start,
                                  execution=f['duration'], after=gap, init=cold.get(key),
                                  second=start // 1000 % 60,
                                  create_store=times.get((key, 'create_store')),
                                  list_sessions=times.get((key, 'list_sessions'))))
    paired = sum(map(len, groups.values()))
    result = dict(status=dict(statuses), successful_ms=stats(totals), paired=paired,
                  unpaired=len(totals)-paired, excluded_return_gap_ms=stats(late_returns))
    for name, items in groups.items():
        result[name] = {field: stats(s[field] for s in items if s[field] is not None)
                        for field in ('total', 'before', 'execution', 'after', 'init',
                                      'create_store', 'list_sessions')}
    for early, label in [(True, 'seconds_00_09'), (False, 'seconds_10_59')]:
        result['reused'][label] = stats(s['total'] for s in groups['reused']
                                        if (s['second'] < 10) == early)
    if totals and paired < .9 * len(totals):
        result['warning'] = 'Low match rate. Check gateway clock offset, ingestion lag and concurrency.'
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--env-id', required=True)
    parser.add_argument('--hours', type=int, default=24)
    args = parser.parse_args()
    if not 1 <= args.hours <= 168:
        parser.error('--hours must be between 1 and 168')
    end = datetime.now(CST).replace(microsecond=0)
    interval = f'{end-timedelta(hours=args.hours):%Y-%m-%d %H:%M:%S},{end:%Y-%m-%d %H:%M:%S}'
    try:
        report = analyze(*(search(args.env_id, interval, q) for q in (ACCESS, INVOKES, INIT, STAGES)))
    except (OSError, subprocess.TimeoutExpired, KeyError, TypeError, ValueError):
        raise SystemExit('Cannot read the expected CloudBase log fields. Check tcb and CLS format.') from None
    print(json.dumps(dict(window_utc8=interval, **report), indent=2))


if __name__ == '__main__':
    main()
