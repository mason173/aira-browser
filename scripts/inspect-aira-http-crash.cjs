// Usage: node scripts/inspect-aira-http-crash.cjs path/to/cppcrash.log
'use strict';
const fs = require('node:fs');

function inspectHttpCrash(text) {
  const lines = text.split(/\r?\n/);
  const start = lines.findIndex(line => /^AIRA_HTTP_TRACE v1 pid=\d+ \|/.test(line));
  if (start < 0) return '这份日志没有 AIRA_HTTP_TRACE 请求记录。';
  const tracePid = lines[start].match(/pid=(\d+)/)[1];
  const processPid = lines.find(line => /^Pid:\s*\d+\s*$/.test(line))?.match(/\d+/)[0];
  if (processPid && processPid !== tracePid) return '请求记录与崩溃进程的 PID 不同，无法归因。';
  const rows = [];
  for (const line of lines.slice(start + 1)) {
    const fields = line.trim().match(/^(\d+) (\d+) (\d+) ([a-z_]+) ([a-z_]+) (\d+)$/);
    if (!fields) break;
    rows.push({ seq: Number(fields[1]), time: Number(fields[2]), id: Number(fields[3]),
      source: fields[4], event: fields[5], count: Number(fields[6]) });
  }
  if (!rows.length) return '找到了请求记录头，未读取到完整事件。';
  rows.sort((a, b) => a.seq - b.seq);
  const active = new Map();
  const last = rows[rows.length - 1];
  const output = ['按发生顺序排列，时间相对于最后一条请求记录。'];
  for (const row of rows) {
    if (row.event === 'start' || row.event === 'still_active') active.set(row.id, row.source);
    if (['ok', 'error', 'release'].includes(row.event)) active.delete(row.id);
    output.push(`#${row.seq}  ${row.time - last.time}ms  req=${row.id}  ${row.source}  ${row.event}  active=${row.count}`);
  }
  const owners = [...active].map(([id, source]) => `#${id} ${source}`);
  output.push(`最后一次记录时有 ${last.count} 笔系统 HTTP 请求在途。`);
  if (owners.length) output.push(`能关联到的请求为 ${owners.join('、')}。`);
  if (rows[0].seq > 1) output.push('较早的事件已被覆盖。');
  return output.join('\n');
}

module.exports = { inspectHttpCrash };
if (require.main === module) {
  if (process.argv.length !== 3) {
    console.error('用法：node scripts/inspect-aira-http-crash.cjs <cppcrash.log>');
    process.exitCode = 1;
  } else {
    console.log(inspectHttpCrash(fs.readFileSync(process.argv[2], 'utf8')));
  }
}
