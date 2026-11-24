# Render the check-script line protocol (see render.sh) as one shared layout.
# Protocol: TITLE <name> | INFO <text> | FAIL|WARN|OPEN <msg> | STAT <group>|k=v ... | ROW <table>|k=v ... | PASS | FAIL
# Any other line is kept verbatim: under the last FAIL/WARN/OPEN entry if it follows one, else in a block after INFO.
function paint(code, s) { return color ? "\033[" code "m" s "\033[0m" : s }
function parse(rest, keys, vals,   n, m) {
  n = 0
  while (match(rest, /[^ =]+=("[^"]*"|[^ ]*)/)) {
    m = substr(rest, RSTART, RLENGTH); rest = substr(rest, RSTART + RLENGTH)
    n++; keys[n] = substr(m, 1, index(m, "=") - 1); vals[n] = substr(m, index(m, "=") + 1)
    if (vals[n] ~ /^".*"$/) vals[n] = substr(vals[n], 2, length(vals[n]) - 2)
  }
  return n
}
function repeat(c, n,   s) { s = ""; while (n-- > 0) s = s c; return s }
function addMsg(kind, msg) { cnt[kind]++; msgs[kind, cnt[kind]] = msg; lastKind = kind; lastIdx = cnt[kind] }
function section(kind, color_code,   i) {
  if (!cnt[kind]) return
  print paint(color_code, kind " (" cnt[kind] ")")
  for (i = 1; i <= cnt[kind]; i++) print "  - " msgs[kind, i]
}
function printStat(g,   i, w) {
  print g
  w = 0
  for (i = 1; i <= statN[g]; i++) if (length(statK[g, i]) > w) w = length(statK[g, i])
  for (i = 1; i <= statN[g]; i++) print "  " statK[g, i] repeat(" ", w - length(statK[g, i])) "  " statV[g, i]
}
function printTable(t,   r, c, w, line, v, num, i, j, tmp, order, nr) {
  nr = rowN[t]
  for (r = 1; r <= nr; r++) order[r] = r
  for (i = 2; i <= nr; i++) {
    tmp = order[i]
    for (j = i - 1; j >= 1 && rowCell[t, order[j], 1] > rowCell[t, tmp, 1]; j--) order[j + 1] = order[j]
    order[j + 1] = tmp
  }
  for (c = 1; c <= colN[t]; c++) {
    w[c] = length(colName[t, c]); num[c] = 1
    for (r = 1; r <= nr; r++) {
      v = rowCell[t, r, c]
      if (length(v) > w[c]) w[c] = length(v)
      if (c == 1 || v !~ /^-?[0-9]+(\.[0-9]+)?$/) num[c] = 0
    }
  }
  print t
  line = ""
  for (c = 1; c <= colN[t]; c++) line = line (c > 1 ? "  " : "") (num[c] ? repeat(" ", w[c] - length(colName[t, c])) colName[t, c] : colName[t, c] repeat(" ", w[c] - length(colName[t, c])))
  sub(/ +$/, "", line); print "  " line
  for (i = 1; i <= nr; i++) {
    r = order[i]; line = ""
    for (c = 1; c <= colN[t]; c++) {
      v = rowCell[t, r, c]
      line = line (c > 1 ? "  " : "") (num[c] ? repeat(" ", w[c] - length(v)) v : v repeat(" ", w[c] - length(v)))
    }
    sub(/ +$/, "", line); print "  " line
  }
}
{
  sub(/\r$/, "")
  if ($0 == "PASS" || $0 == "FAIL") { final = $0; lastKind = ""; next }
  if (match($0, /^(TITLE|INFO|FAIL|WARN|OPEN|STAT|ROW) /)) {
    tag = substr($0, 1, RLENGTH - 1); rest = substr($0, RLENGTH + 1)
    if (tag == "TITLE") { title = rest; lastKind = ""; next }
    if (tag == "INFO") { nInfo++; info[nInfo] = rest; lastKind = ""; next }
    if (tag == "FAIL" || tag == "WARN" || tag == "OPEN") { addMsg(tag, rest); next }
    lastKind = ""
    sep = index(rest, "|"); grp = substr(rest, 1, sep - 1); n = parse(substr(rest, sep + 1), k, v)
    if (tag == "STAT") {
      if (!(("S" grp) in seen)) { seen["S" grp] = 1; nBlock++; blockType[nBlock] = "S"; blockName[nBlock] = grp }
      for (i = 1; i <= n; i++) { statN[grp]++; statK[grp, statN[grp]] = k[i]; statV[grp, statN[grp]] = v[i] }
    } else {
      if (!(("R" grp) in seen)) {
        seen["R" grp] = 1; nBlock++; blockType[nBlock] = "R"; blockName[nBlock] = grp
        colN[grp] = n; for (i = 1; i <= n; i++) colName[grp, i] = k[i]
      }
      rowN[grp]++
      for (i = 1; i <= n; i++) rowCell[grp, rowN[grp], i] = v[i]
    }
    next
  }
  if (lastKind != "") { msgs[lastKind, lastIdx] = msgs[lastKind, lastIdx] "\n    " $0; next }
  nOther++; other[nOther] = $0
}
END {
  if (title != "") print "== " title " =="
  for (i = 1; i <= nInfo; i++) print "  " info[i]
  for (i = 1; i <= nOther; i++) print "  " other[i]
  section("FAIL", "31"); section("WARN", "33"); section("OPEN", "36")
  for (b = 1; b <= nBlock; b++) {
    if (blockType[b] == "S") printStat(blockName[b]); else printTable(blockName[b])
  }
  if (final == "PASS") print "RESULT: " paint("32", "PASS")
  else if (final == "FAIL") print "RESULT: " paint("31", "FAIL") " (" cnt["FAIL"] + 0 " fail, " cnt["WARN"] + 0 " warn)"
}
