"""Offline checks for the read-only CloudBase report."""
import importlib.util
import json
from pathlib import Path
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('chat_latency', Path(__file__).resolve().parents[1] / 'tools/chat_latency.py')
latency = importlib.util.module_from_spec(spec)
spec.loader.exec_module(latency)


def access(second=0, ms=1600, status=200, target=1):
    return dict(startAt=f'2026-12-13T08:00:{second:02d}.000Z', timeCost=ms, statusCode=status, sessions=target)


def invoke(key, second=0, before=600, duration=970, container='instance'):
    start = latency.gateway_ms(access(second)['startAt']) + before
    return dict(request_id=key, start_time=start, container_id=container,
                duration=duration, function_invoke_end_time=start + duration + 10)


class ChatLatency(unittest.TestCase):
    def test_clock_and_cold_start_vs_reuse(self):
        self.assertEqual(latency.gateway_ms(access()['startAt']), 1797120000000)
        result = latency.analyze(
            [access(), access(7), access(10, 200), access(20, 2, 499)],
            [invoke('warm1', 7, 1510, 60), invoke('private-id'), invoke('warm2', 10, 90, 80)],
            [dict(request_id='private-id', cold_ms='110')])
        self.assertEqual(result['status'], {'200': 3, '499': 1})
        self.assertEqual(result['cold']['init']['p50'], 110)
        self.assertEqual(result['cold']['after']['p50'], 20)
        self.assertEqual(result['reused']['before']['max'], 1510)
        self.assertEqual(result['reused']['seconds_00_09']['over1500'], 1)
        self.assertEqual(result['reused']['seconds_10_59']['n'], 1)
        self.assertNotIn('private-id', json.dumps(result))

    def test_no_init_record_at_window_boundary(self):
        report = latency.analyze([access()], [invoke('first')], [])
        self.assertEqual(report['unknown']['total']['n'], 1)
        self.assertEqual(report['cold']['total']['n'], 0)
        self.assertEqual(report['reused']['total']['n'], 0)

    def test_stage_timings_are_joined_by_invocation_and_missing_is_not_zero(self):
        report = latency.analyze([access(), access(10)], [invoke('first'), invoke('next', 10)],
                                 [dict(request_id='first', cold_ms='100')],
                                 [dict(request_id='first', stage='list_sessions', elapsed='80'),
                                  dict(request_id='first', stage='create_store', elapsed='531'),
                                  dict(request_id='public', stage='create_store', elapsed='200')])
        self.assertEqual(report['cold']['create_store']['p50'], 531)
        self.assertEqual(report['cold']['list_sessions']['p50'], 80)
        self.assertEqual(report['reused']['list_sessions']['n'], 0)
        self.assertEqual(report['reused']['create_store']['n'], 0)

    def test_nonunique_pairings_and_late_return_stay_in_overall_stats(self):
        for requests, events in [
            ([access(), access(target=0)], [invoke('shared')]),
            ([access()], [invoke('first'), invoke('second')]),
            ([access()], [invoke('early', duration=70)]),
            ([access()], []),
        ]:
            report = latency.analyze(requests, events, [])
            self.assertEqual(report['unpaired'], 1)
            self.assertEqual(report['successful_ms']['over1500'], 1)
            self.assertIn('warning', report)

    def test_empty_and_threshold(self):
        self.assertEqual(latency.analyze([], [], [])['paired'], 0)
        self.assertEqual(latency.stats([1500, 1501])['over1500'], 1)
        self.assertEqual(latency.stats(range(1, 101))['p95'], 95)

    @patch.object(latency.subprocess, 'run')
    def test_truncation_fails_closed(self, run):
        run.return_value.returncode = 0
        for done, rows in [(False, []), (True, ['{}'] * latency.LIMIT)]:
            run.return_value.stdout = json.dumps({'data': {'LogResults': {
                'ListOver': done, 'AnalysisRecords': rows}}})
            with self.assertRaisesRegex(SystemExit, 'truncated'):
                latency.search('fixture', '1h', latency.INIT)
