"""
Dashboard query check — dry-run every query the dashboard sends to BigQuery

The dashboard's queries name their columns, so a gold column renamed or dropped
breaks them (docs/conventions.md, "Columns by name"). `dbt build` catches that
for the models that build gold, but nothing checks the reads: the first thing
to fail is a page render. A dry run validates each query's tables and columns
without reading a row, and is billed nothing.

Usage:
  python scripts/check-dashboard-queries.py

Run by CI/CD after the post-deploy transform (.github/workflows/ci.yml), so
gold already holds the schema the deployed models build. Checking before that
would compare new queries against the previous build's columns.

The queries are read from serve/app.py's source rather than imported, because
importing it starts Streamlit. Each is an f-string naming PROJECT_ID and
GOLD_DATASET, substituted here from the environment variables app.py reads, so
BQ_DATASET_ID=dev_gold checks a local build instead.
"""

# Import standard libraries
import ast
import os
import pathlib
import sys

# Import third party libraries
from google.cloud import bigquery

APP = pathlib.Path(__file__).resolve().parents[1] / 'serve' / 'app.py'

# The f-string fields the dashboard's queries interpolate, with the defaults
# app.py itself falls back to (serve/app.py, Data).
FIELDS = {
    'PROJECT_ID':   os.getenv('GCP_PROJECT_ID', 'mbta-reliability-analytics'),
    'GOLD_DATASET': os.getenv('BQ_DATASET_ID', 'gold'),
}

# Characters of a BigQuery error kept in the report.
MAX_ERROR_CHARS = 300


def fail(message):
    """Report a problem with this check itself and exit non-zero."""
    print(message, file=sys.stderr)
    sys.exit(1)


def is_query_call(node):
    """True for a `….query(<one argument>)` call."""
    return (isinstance(node, ast.Call)
            and isinstance(node.func, ast.Attribute)
            and node.func.attr == 'query'
            and len(node.args) == 1)


def sql_of(node, where):
    """The SQL of a string or f-string node, with its fields substituted."""
    if isinstance(node, ast.Constant):
        return node.value
    if not isinstance(node, ast.JoinedStr):
        fail(f"{where}: a query this check can't read; it needs updating")

    sql = []
    for piece in node.values:
        if isinstance(piece, ast.Constant):
            sql.append(piece.value)
        elif isinstance(piece.value, ast.Name) and piece.value.id in FIELDS:
            sql.append(FIELDS[piece.value.id])
        else:
            fail(f"{where}: a query field this check can't resolve; it needs updating")
    return ''.join(sql)


def queries_in(source):
    """
    Every (function name, SQL) pair in the dashboard: the argument of each
    `….query(…)` call, with its f-string fields filled in.
    """
    tree = ast.parse(source)

    found = {}
    for function in (node for node in ast.walk(tree) if isinstance(node, ast.FunctionDef)):
        for node in ast.walk(function):
            if is_query_call(node):
                found.setdefault(id(node), (function.name, node))

    # Each query sits in its own loader function. One outside them would be
    # skipped silently, so stop rather than report a clean run.
    if len([node for node in ast.walk(tree) if is_query_call(node)]) != len(found):
        fail(f'{APP.name}: a query outside a function; this check needs updating')

    return sorted((name, sql_of(node.args[0], name)) for name, node in found.values())


if __name__ == '__main__':
    queries = queries_in(APP.read_text(encoding='utf-8'))
    if not queries:
        fail(f'{APP.name}: no queries found; this check needs updating')

    dataset = f"{FIELDS['PROJECT_ID']}.{FIELDS['GOLD_DATASET']}"
    print(f'Checking {len(queries)} dashboard queries against {dataset}')

    client = bigquery.Client(project=FIELDS['PROJECT_ID'])
    failures = []
    for name, sql in queries:
        try:
            client.query(sql, job_config=bigquery.QueryJobConfig(dry_run=True))
        except Exception as error:
            failures.append((name, ' '.join(str(error).split())[:MAX_ERROR_CHARS]))
            print(f'FAILED  {name}')
        else:
            print(f'ok      {name}')

    # Results go to stdout, including the errors: stderr is written unbuffered
    # and would otherwise land above them in a CI log. Only a problem with the
    # check itself, which stops the run, goes to stderr (fail() above).
    for name, error in failures:
        print(f'\n{name}:\n  {error}')

    print(f'\n{len(queries)} checked, {len(failures)} failed')
    sys.exit(1 if failures else 0)
