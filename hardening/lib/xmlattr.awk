# xmlattr.awk - define/atualiza atributos em TODAS as tags de abertura <tag ...>
# uso: awk -v tag="deployment-scanner" -v attrs="scan-enabled=false" -f xmlattr.awk arquivo
# Suporta tags em multiplas linhas. Nao suporta '>' dentro de valor de atributo.
BEGIN {
  nattr = split(attrs, a, " ")
  intag = 0
  buf = ""
}
function applyattrs(t,   i, kv, name, val, re, pos) {
  for (i = 1; i <= nattr; i++) {
    kv = a[i]
    if (kv == "") continue
    name = kv
    sub(/=.*/, "", name)
    val = kv
    sub(/^[^=]*=/, "", val)
    re = name "=\"[^\"]*\""
    if (match(t, re)) {
      t = substr(t, 1, RSTART - 1) name "=\"" val "\"" substr(t, RSTART + RLENGTH)
    } else {
      if (substr(t, length(t) - 1, 2) == "/>") pos = length(t) - 2
      else pos = length(t) - 1
      t = substr(t, 1, pos) " " name "=\"" val "\"" substr(t, pos + 1)
    }
  }
  return t
}
{
  line = $0
  out = ""
  while (length(line) > 0) {
    if (!intag) {
      m = match(line, "<" tag "([ \t>/]|$)")
      if (m == 0) { out = out line; line = ""; break }
      out = out substr(line, 1, m - 1)
      line = substr(line, m)
      intag = 1
      buf = ""
    }
    if (intag) {
      p = index(line, ">")
      if (p == 0) { buf = buf line; line = "" }
      else {
        buf = buf substr(line, 1, p)
        line = substr(line, p + 1)
        out = out applyattrs(buf)
        intag = 0
        buf = ""
      }
    }
  }
  print out
}
END {
  if (intag) {
    printf "xmlattr: tag <%s> sem fechamento '>' no arquivo\n", tag > "/dev/stderr"
    exit 1
  }
}
