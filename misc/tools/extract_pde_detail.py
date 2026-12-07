#!/usr/bin/env python3
"""Generic PDE export -> line-item detail (別紙) extractor for Redshift APEX.

Reads a PDE export bundle and emits threshold-filtered *affected-object* lists — which
tables have stale statistics, high delete-marked ratio, or skew; which queries spill;
single-row INSERT abuse; datashare consumption errors; Spectrum file layout — as a
Markdown 別紙 plus Excel-openable CSVs.

This is the evidence layer the customer report (see
redshift-operation-review/references/customer-report.md) points at: the report shows a
top-N per finding and links here for the full list. Every value is read from the CSV;
nothing is invented. Thresholds are this tool's defaults, printed in the output, and
overridable — they are not AWS guidance.

Read-only: parses CSV only. No AWS API calls, no database access. Standard library only,
so it runs anywhere Python 3.8+ is available.

Usage:
  python3 extract_pde_detail.py --bundle <dir> [--out <dir>]
      [--shape serverless|provisioned|auto]
      [--stats-off 10] [--deletion-pct 2] [--skew 4] [--top 20]

<dir> may contain the PDE CSVs directly (a single cluster/workgroup) or one subfolder per
target (e.g. pde-data-<ts>-<name>_api). Targets are auto-detected by the presence of
TableInfo.csv. Works for both provisioned clusters and serverless workgroups; the CSV
schema is shared. Missing CSVs degrade to an empty section rather than an error.
"""

import argparse
import csv
import glob
import re
import sys
from pathlib import Path

STAGING_RE = re.compile(r'(_\d{8})|(\d{12})|releasetemp|_old(_data)?|_bk\d*|_temp\d*|_before\b', re.I)


def read_csv(path):
    """PDE CSVs are single-quote quoted. Return list of dicts with stripped values.

    Customer exports are not always UTF-8 (Japanese Windows often emits cp932), so try a
    few encodings before giving up rather than crashing the whole run on one file."""
    if path is None or not Path(path).exists():
        return []
    raw = None
    for enc in ('utf-8-sig', 'utf-8', 'cp932', 'shift_jis', 'latin-1'):
        try:
            raw = Path(path).read_text(encoding=enc)
            break
        except (UnicodeDecodeError, LookupError):
            continue
    if raw is None:
        return []
    rows = list(csv.reader(raw.splitlines(), quotechar="'", skipinitialspace=True))
    if not rows:
        return []
    header = [h.strip().strip("'") for h in rows[0]]
    out = []
    for r in rows[1:]:
        if not r:
            continue
        out.append({header[i]: (r[i].strip() if i < len(r) else '') for i in range(len(header))})
    return out


def get(row, *names, default=''):
    for n in names:
        if n in row and row[n] != '':
            return row[n]
    return default


def fnum(v):
    try:
        return float(str(v).strip())
    except (ValueError, AttributeError):
        return None


def inum(v):
    try:
        return int(float(str(v).strip()))
    except (ValueError, AttributeError):
        return None


def comma(n):
    try:
        return f'{int(float(n)):,}'
    except (ValueError, TypeError):
        return '' if n is None else str(n)


def gb(mb):
    v = fnum(mb)
    return f'{v / 1024:,.0f}' if v is not None else ''


def discover_targets(bundle):
    """Return [(label, dir)]. Single target if CSVs are directly under bundle,
    else one entry per subfolder that contains TableInfo.csv."""
    bundle = Path(bundle)
    if (bundle / 'TableInfo.csv').exists():
        return [(bundle.name, bundle)]
    targets = []
    for sub in sorted(bundle.iterdir()):
        if sub.is_dir() and (sub / 'TableInfo.csv').exists():
            label = re.sub(r'^pde-data-\d+-', '', sub.name)
            label = re.sub(r'_api$', '', label)
            targets.append((label, sub))
    return targets


def detect_shape(targets):
    """serverless if any target has RPUDetails/ServerlessScaling; provisioned if NodeDetails."""
    for _, d in targets:
        if (d / 'ServerlessScaling.csv').exists() or (d / 'RPUDetails.csv').exists():
            return 'serverless'
    for _, d in targets:
        if (d / 'NodeDetails.csv').exists() or (d / 'WLMConfig.csv').exists():
            return 'provisioned'
    return 'unknown'


def extract(bundle, out_dir, shape, th):
    targets = discover_targets(bundle)
    if not targets:
        print(f'ERROR: no TableInfo.csv found under {bundle} (nor in subfolders).', file=sys.stderr)
        return 1
    if shape == 'auto':
        shape = detect_shape(targets)

    stale, deletion, skew, staging, small_ins, topq, ds_err, spectrum, mv_rows, spill_tot = \
        [], [], [], [], [], [], [], [], [], []

    for label, d in targets:
        for t in read_csv(d / 'TableInfo.csv'):
            name = f"{get(t, 'namespace', 'schema')}.{get(t, 'table_name', 'table')}"
            rows = inum(get(t, 'tbl_rows'))
            so = fnum(get(t, 'stats_off'))
            dele = fnum(get(t, 'pct_rows_marked_for_deletion'))
            sk = fnum(get(t, 'skew_rows'))
            dist = get(t, 'diststyle')
            sk1 = get(t, 'sortkey1')
            if so is not None and so >= th['stats_off']:
                stale.append([label, name, rows, dist, sk1, so, dele])
            if dele is not None and dele >= th['deletion']:
                deletion.append([label, name, rows, dist, dele])
            if sk is not None and sk >= th['skew']:
                skew.append([label, name, rows, dist, sk])
            if STAGING_RE.search(get(t, 'table_name')):
                staging.append([label, name, rows, dist])
        for r in read_csv(d / 'SmallInsertQueries.csv'):
            small_ins.append([label, get(r, 'user_name'), get(r, 'target_table'), get(r, 'query_type'),
                              inum(get(r, 'execution_count')), get(r, 'min_rows_inserted'),
                              get(r, 'max_rows_inserted'), get(r, 'sample_query_id')])
        for r in read_csv(d / 'Top50QueriesByRunTime.csv'):
            topq.append([label, get(r, 'query_id'), get(r, 'query_type'),
                         fnum(get(r, 'elapsed_time_sec', 'execution_time_sec')),
                         fnum(get(r, 'total_disk_spill_mb')), fnum(get(r, 'remote_disk_spill_mb')),
                         (get(r, 'table_list'))[:80]])
        for r in read_csv(d / 'DataShareConsumerUsage.csv'):
            err = inum(get(r, 'total_request_error_count'))
            if err:
                ds_err.append([label, get(r, 'request_date'), get(r, 'user_name'),
                               inum(get(r, 'query_count')), err])
        for r in read_csv(d / 'ExtQueryPerformance.csv'):
            spectrum.append([label, get(r, 'external_table_name'), get(r, 'file_format'),
                             get(r, 'is_table_partitioned'), inum(get(r, 'external_table_partition_count')),
                             fnum(get(r, 'pct_of_query_using_partition_pruning')),
                             inum(get(r, 'avg_files')), fnum(get(r, 'avg_file_size_mb')),
                             fnum(get(r, 'total_elapsed_sec'))])
        mv_rows.append([label, len(read_csv(d / 'MaterializedView.csv'))])
        lt = rt = 0.0
        for r in read_csv(d / 'UsagePattern.csv'):
            lt += fnum(get(r, 'total_local_disk_spill_mb')) or 0
            rt += fnum(get(r, 'total_remote_disk_spill_mb')) or 0
        spill_tot.append([label, lt, rt])

    stale.sort(key=lambda x: (-(x[5] or 0), -(x[2] or 0)))
    deletion.sort(key=lambda x: -(x[4] or 0))
    skew.sort(key=lambda x: -(x[4] or 0))
    staging.sort(key=lambda x: -(x[2] or 0))
    small_ins.sort(key=lambda x: -(x[4] or 0))
    topq_spill = sorted([r for r in topq if r[4]], key=lambda x: -(x[4] or 0))
    topq_time = sorted(topq, key=lambda x: -(x[3] or 0))
    ds_err.sort(key=lambda x: -(x[4] or 0))
    spectrum.sort(key=lambda x: -(x[8] or 0))

    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)

    def dump(name, header, rows):
        with open(out / name, 'w', encoding='utf-8-sig', newline='') as f:
            w = csv.writer(f)
            w.writerow(header)
            w.writerows(rows)

    dump('stale_stats.csv', ['target', 'table', 'rows', 'diststyle', 'sortkey1', 'stats_off', 'deletion_pct'], stale)
    dump('deletion.csv', ['target', 'table', 'rows', 'diststyle', 'deletion_pct'], deletion)
    dump('skew.csv', ['target', 'table', 'rows', 'diststyle', 'skew_rows'], skew)
    dump('staging_tables.csv', ['target', 'table', 'rows', 'diststyle'], staging)
    dump('small_insert.csv', ['target', 'user', 'target_table', 'type', 'exec_count', 'min_rows', 'max_rows', 'sample_query_id'], small_ins)
    dump('top_spill_queries.csv', ['target', 'query_id', 'type', 'elapsed_sec', 'total_spill_mb', 'remote_spill_mb', 'tables'], topq_spill)
    dump('datashare_errors.csv', ['target', 'date', 'user', 'query_count', 'error_count'], ds_err)
    dump('spectrum.csv', ['target', 'external_table', 'format', 'partitioned', 'partitions', 'pruning_pct', 'avg_files', 'avg_file_mb', 'total_elapsed_sec'], spectrum)
    dump('spill_totals.csv', ['target', 'local_mb', 'remote_mb', 'local_tb', 'total_tb'],
         [[w, round(a), round(b), round(a / 1024 / 1024, 2), round((a + b) / 1024 / 1024, 2)] for w, a, b in spill_tot])

    def mdtable(header, rows, fmt=None):
        o = ['| ' + ' | '.join(header) + ' |', '|' + '|'.join(['---'] * len(header)) + '|']
        for r in rows:
            cells = []
            for i, v in enumerate(r):
                if fmt and i in fmt:
                    v = fmt[i](v)
                cells.append('' if v is None else str(v))
            o.append('| ' + ' | '.join(cells) + ' |')
        return '\n'.join(o)

    top = th['top']
    L = []
    L.append('# Redshift 健康診断 明細（別紙）')
    L.append('')
    L.append(f'> DRAFT。PDE エクスポート `{bundle}` から機械抽出（形態: {shape}、対象: {len(targets)}）。数値は実測、'
             f'閾値は本ツールの既定（stats_off≥{th["stats_off"]} / 削除≥{th["deletion"]}% / skew≥{th["skew"]}）で AWS 公式値ではない。')
    L.append('> Excel 版は同フォルダの `*.csv`。')
    L.append('')
    L.append(f'## 1. 統計陳腐化（stats_off ≥ {th["stats_off"]}）— {len(stale)} 件')
    L.append(mdtable(['対象', 'テーブル', '行数', '分散', 'sortkey1', 'stats_off', '削除%'], stale, fmt={2: comma}))
    L.append('')
    L.append(f'## 2. 削除マーク行の比率が高い（≥ {th["deletion"]}%）— {len(deletion)} 件')
    L.append(mdtable(['対象', 'テーブル', '行数', '分散', '削除%'], deletion, fmt={2: comma}))
    L.append('')
    L.append(f'## 3. データ偏り（skew_rows ≥ {th["skew"]}）— {len(skew)} 件')
    L.append(mdtable(['対象', 'テーブル', '行数', '分散', 'skew_rows'], skew, fmt={2: comma}))
    L.append('')
    L.append(f'## 4. 古い日付を含むステージング/一時テーブル — {len(staging)} 件')
    L.append(mdtable(['対象', 'テーブル', '行数', '分散'], staging, fmt={2: comma}))
    L.append('')
    L.append(f'## 5. 単一行/小規模 INSERT（SmallInsertQueries 全件）— {len(small_ins)} 件')
    L.append(mdtable(['対象', 'ユーザー', '対象テーブル', '種別', '実行回数', '最小行', '最大行', 'query_id'], small_ins, fmt={4: comma}))
    L.append('')
    L.append(f'## 6. スピル上位クエリ（Top{top}、query-tuning 引き渡し用）')
    L.append(mdtable(['対象', 'query_id', '種別', '実行秒', 'スピルGB', 'リモートGB', '関与テーブル(先頭)'], topq_spill[:top], fmt={4: gb, 5: gb}))
    L.append('')
    L.append(f'### 実行時間上位（Top{top}）')
    L.append(mdtable(['対象', 'query_id', '種別', '実行秒', 'スピルGB', 'リモートGB', '関与テーブル(先頭)'], topq_time[:top], fmt={4: gb, 5: gb}))
    L.append('')
    L.append(f'## 7. データシェア消費エラー（error>0）— {len(ds_err)} 行')
    L.append(mdtable(['対象', '日付', 'ユーザー', 'クエリ数', 'エラー数'], ds_err, fmt={3: comma, 4: comma}))
    L.append('')
    L.append(f'## 8. Spectrum 外部テーブル（経過時間降順）— {len(spectrum)} 件')
    L.append(mdtable(['対象', '外部テーブル', '形式', 'PT有', 'PT数', '枝刈り%', '平均ファイル数', '平均MB', '総経過秒'], spectrum, fmt={4: comma, 6: comma}))
    L.append('')
    L.append('## 9. マテリアライズドビュー行数')
    L.append(mdtable(['対象', 'MV 行数'], mv_rows))
    L.append('')
    L.append('## 10. スピル総量（UsagePattern 観測窓の合計）')
    L.append(mdtable(['対象', 'ローカル合計MB', 'リモート合計MB', 'ローカルTB'],
                     [[w, comma(round(a)), comma(round(b)), round(a / 1024 / 1024, 2)] for w, a, b in spill_tot]))
    L.append('')

    (out / 'detail-summary.md').write_text('\n'.join(L), encoding='utf-8')
    print(f'WROTE {out}/detail-summary.md and {len(list(out.glob("*.csv")))} CSVs '
          f'(shape={shape}, targets={len(targets)})')
    print('COUNTS stale=%d deletion=%d skew=%d staging=%d small_insert=%d topq=%d ds_err=%d spectrum=%d'
          % (len(stale), len(deletion), len(skew), len(staging), len(small_ins), len(topq), len(ds_err), len(spectrum)))
    return 0


def main():
    ap = argparse.ArgumentParser(description='Extract PDE line-item detail (別紙) for the customer report.')
    ap.add_argument('--bundle', required=True, help='PDE export dir (CSVs directly, or one subfolder per target)')
    ap.add_argument('--out', help='output dir (default: <bundle>/detail)')
    ap.add_argument('--shape', default='auto', choices=['serverless', 'provisioned', 'auto'])
    ap.add_argument('--stats-off', type=float, default=10.0)
    ap.add_argument('--deletion-pct', type=float, default=2.0)
    ap.add_argument('--skew', type=float, default=4.0)
    ap.add_argument('--top', type=int, default=20)
    args = ap.parse_args()

    bundle = Path(args.bundle)
    if not bundle.is_dir():
        print(f'error: not a directory: {bundle}', file=sys.stderr)
        return 1
    out_dir = args.out or (bundle / 'detail')
    th = {'stats_off': args.stats_off, 'deletion': args.deletion_pct, 'skew': args.skew, 'top': args.top}
    return extract(bundle, out_dir, args.shape, th)


if __name__ == '__main__':
    sys.exit(main())
