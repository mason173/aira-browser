// Usage: node scripts/inspect-aira-http-crash.cjs path/to/cppcrash.log
'use strict';
const fs = require('node:fs');

function readSessions(lines) {
  const sessions = [];
  let session;
  for (const line of lines) {
    const header = line.match(/^AIRA_HTTP_TRACE v2 pid=(\d+) start_ms=(\d+) tz=([+-]\d{4}) \|/) ??
      line.match(/^AIRA_HTTP_TRACE v1 pid=(\d+) \|/);
    if (header) {
      session = { pid: header[1], started: Number(header[2] ?? 0), zone: header[3],
        previousCrash: line.match(/ \| cpp=(\d+)@(\d+)/), rows: [] };
      if (sessions.length && session.started) sessions.at(-1).nextStart = session.started;
      sessions.push(session);
      continue;
    }
    if (!session) continue;
    const fields = line.trim().match(/^(\d+) (\d+) (\d+) ([a-z_]+) ([a-z_]+) (\d+)$/);
    if (!fields) {
      session = undefined;
      continue;
    }
    session.rows.push({ seq: Number(fields[1]), time: Number(fields[2]), id: Number(fields[3]),
      source: fields[4], event: fields[5], count: Number(fields[6]) });
  }
  return sessions;
}

function inspectHttpCrash(text) {
  const sessions = readSessions(text.split(/\r?\n/));
  if (!sessions.length) return '这份日志没有 AIRA_HTTP_TRACE 请求记录。';
  const pid = text.match(/^Pid:\s*(\d+)\s*$/m)?.[1];
  const timestamp = text.match(/^Timestamp:[ \t]*(.+)$/m)?.[1].trim();
  if (!pid) {
    const exits = new Map();
    for (const [index, session] of sessions.entries()) {
      const info = session.previousCrash;
      if (!info) continue;
      const time = Number(info[2]);
      const candidate = sessions.slice(0, index).findLast(s => s.started <= time);
      if (candidate?.pid === info[1] && time <= session.started) exits.set(candidate, time);
    }
    return sessions.map(s => {
      const exit = exits.get(s);
      const title = exit ? '本地确认的原生崩溃 ' + new Date(exit).toISOString() : '本地请求记录';
      return '进程 ' + s.pid + '（' + title + '）\n' + describeRows(s.rows.filter(row => !exit || row.time <= exit));
    }).join('\n\n');
  }
  const matches = sessions.filter(s => s.pid === pid);
  if (!matches.length) return '请求记录与崩溃进程的 PID 不同，无法归因。';
  // v1 did not record the device time zone. Preserve the legacy PID-only report.
  const lifetime = text.match(/^Process life time:[ \t]*(\d+)s\s*$/m);
  const candidates = [];
  for (const session of matches) {
    let cutoff = Infinity;
    if (timestamp && session.zone) {
      const iso = timestamp.replace(' ', 'T');
      cutoff = Date.parse(/(Z|[+-]\d\d:?\d\d)$/.test(iso) ? iso : iso + session.zone);
      if (!Number.isFinite(cutoff) || session.started > cutoff || session.nextStart <= cutoff) continue;
      // The OS reports whole seconds. Journal initialization happens after process creation.
      if (lifetime && session.started < cutoff - (Number(lifetime[1]) + 1) * 1000) continue;
    }
    candidates.push({ session, cutoff });
  }
  candidates.sort((a, b) => b.session.started - a.session.started);
  if (!candidates.length || (candidates.length > 1 && (!timestamp ||
      candidates[0].session.started === candidates[1].session.started))) {
    return '无法根据崩溃时间匹配请求记录。';
  }
  const { session, cutoff } = candidates[0];
  return describeRows(session.rows.filter(row => row.time <= cutoff));
}

function describeRows(rows) {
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
