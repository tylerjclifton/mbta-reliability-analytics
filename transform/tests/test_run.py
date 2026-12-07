"""
Transform entrypoint tests — transform/run.py

Covers the structured reports the entrypoint logs: the checks that warned, and
a failure raised by the entrypoint itself rather than by dbt.

These sit beside dbt's own tests, the .sql files in this folder. dbt reads only
those (test-paths in dbt_project.yml) and pytest only this.

sys.excepthook is global, and ingest/common/run.py installs one too, so the
report is driven through the module's own handler rather than through whichever
hook survived collection; a separate test covers it being installed.
"""

# Import standard libraries
import importlib
import json
import sys

# Import the transform entrypoint under test
import run


def last_report(capsys):
    """The structured report the entrypoint printed to stdout."""
    return json.loads(capsys.readouterr().out.strip().splitlines()[-1])


# ── Failures raised here, not by dbt ──────────────────────────────────────────

def test_a_missing_results_file_reports_job_failed(monkeypatch, capsys, tmp_path):
    """
    A step that exits 0 without writing its results file still reports, so the
    alerting policy has something to match (infra/monitoring.tf).
    """
    monkeypatch.setenv('CLOUD_RUN_TASK_ATTEMPT', '0')
    monkeypatch.setenv('MAX_RETRIES', '0')
    monkeypatch.setattr(run.sys, '__excepthook__', lambda *args: None)

    try:
        run.warnings_in(tmp_path / 'run_results.json')
    except FileNotFoundError as error:
        run._report_uncaught_exception(type(error), error, error.__traceback__)

    report = last_report(capsys)
    assert report['severity'] == 'ERROR'
    assert report['event'] == 'job_failed'
    assert report['job'] == 'transform'
    assert report['message'].startswith('FileNotFoundError')
    assert 'Traceback (most recent call last)' in report['message']


def test_the_entrypoint_installs_its_exception_hook():
    """Installed at import, so an unhandled failure reports rather than exits."""
    original = sys.excepthook
    try:
        importlib.reload(run)
        assert sys.excepthook is run._report_uncaught_exception
    finally:
        sys.excepthook = original


# ── Warning reports ───────────────────────────────────────────────────────────

def test_a_stale_source_is_reported_with_its_threshold(tmp_path):
    results = tmp_path / 'sources.json'
    results.write_text(json.dumps({'results': [{
        'status':        'warn',
        'unique_id':     'source.mbta_reliability_analytics.bronze.mbta_alerts',
        'criteria':      {'warn_after': {'count': 1, 'period': 'hour'}},
        'max_loaded_at': '2026-12-06T09:15:00.000000+00:00',
    }]}), encoding='utf-8')

    assert run.warnings_in(results) == [
        'source bronze.mbta_alerts: last loaded 2026-12-06 09:15 UTC, warns after 1 hour'
    ]


def test_a_data_test_that_warned_is_reported_with_its_message(tmp_path):
    results = tmp_path / 'run_results.json'
    results.write_text(json.dumps({'results': [
        {
            'status':    'warn',
            'unique_id': 'test.mbta_reliability_analytics.accepted_range_gold_rail_ridership.a1b2c3',
            'message':   'Got 3 results, configured to warn if != 0',
        },
        {'status': 'pass', 'unique_id': 'model.mbta_reliability_analytics.rail_incidents'},
    ]}), encoding='utf-8')

    assert run.warnings_in(results) == [
        'test accepted_range_gold_rail_ridership: Got 3 results, configured to warn if != 0'
    ]


def test_a_run_with_nothing_to_report_warns_nothing(tmp_path, capsys):
    results = tmp_path / 'run_results.json'
    results.write_text(json.dumps({'results': [
        {'status': 'success', 'unique_id': 'model.mbta_reliability_analytics.rail_incidents'},
    ]}), encoding='utf-8')

    assert run.warnings_in(results) == []
    run.report_warnings([])
    assert capsys.readouterr().out == ''
