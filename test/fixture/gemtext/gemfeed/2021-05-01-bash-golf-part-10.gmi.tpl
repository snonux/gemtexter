<< # A comment
# Bash Golf Part 10 & R|D \1

> Published at 2021-05-01T11:00:00+01:00, last updated Sun 10 May 2026

<< template::inline::rindex bash-golf GEMTEXT

Some paragraph with & and <b> and the gmi format of foo.gmi files.

* ⇢ Fake ToC
* ⇢ ⇢ 3 numbers
* normal
```
starts right after a list
```
<<<
for i in 1 2 3; do
    echo "* item $i"
done
foo=bar
>>>

<< echo "$foo $AUTHOR ${CURRENT_GMI} $($DATE --date @0 +%Y)"
<< template::inline::index bash-golf-part-1.gmi
