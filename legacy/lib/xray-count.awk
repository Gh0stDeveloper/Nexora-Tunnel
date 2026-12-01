XRAY_COUNT_AWK='
  $1 >= cutoff && /accepted/ {
    email=""
    for (i=NF; i>=1; i--) { if ($i ~ /^\[.*\]$/) { email=$i; break } }
    if (email != "") { gsub(/[\[\]]/, "", email); count[email]++ }
  }
  END { for (e in count) print e "\t" count[e] }
'
