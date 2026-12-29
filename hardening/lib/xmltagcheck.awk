# xmltagcheck.awk - valida se todas as tags de abertura <tag> possuem attr="valor"
# uso: awk -v tag=... -v attr=... -v value=... -f xmltagcheck.awk arquivo
# exit: 0 = ok (>=1 tag, todas com attr=valor); 1 = tag sem attr=valor; 2 = nenhuma tag
BEGIN { intag = 0; count = 0; bad = 0; buf = "" }
{
  line = $0
  while (length(line) > 0) {
    if (!intag) {
      m = match(line, "<" tag "([ \t>/]|$)")
      if (m == 0) break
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
        count++
        re = attr "=\"" value "\""
        if (buf !~ re) bad++
        intag = 0
        buf = ""
      }
    }
  }
}
END {
  if (count == 0) exit 2
  if (bad > 0) exit 1
  exit 0
}
