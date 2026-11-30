#!/bin/zsh
# measure.sh <app> <label> : launch time, then idle footprint/RSS and CPU% over 20 s after a 15 s settle
SP=${0:h}
# Build the launch timer once: swiftc -O -o "$SP/launchtime" "$SP/launchtime.swift"
[ -x "$SP/launchtime" ] || swiftc -O -o "$SP/launchtime" "$SP/launchtime.swift"
out=$($SP/launchtime "$1"); ms=${out%% *}; pid=${out##* }
sleep 15
t1=$(ps -o time= -p $pid); sleep 20; t2=$(ps -o time= -p $pid)
secs() { echo $1 | awk -F'[:.]' '{ if (NF==4) print $1*3600+$2*60+$3+$4/100; else print $1*60+$2+$3/100 }'; }
cpu=$(echo "$(secs $t2) $(secs $t1)" | awk '{printf "%.1f", ($1-$2)/20*100}')
rss=$(ps -o rss= -p $pid | awk '{printf "%.0f", $1/1024}')
fp=$(footprint -p $pid 2>/dev/null | awk '/phys_footprint:/ {print $2, $3; exit}')
thr=$(ps -M -p $pid | tail -n +2 | wc -l | tr -d ' ')
echo "$2 launch_ms=$ms idle_cpu=$cpu% rss_mb=$rss footprint=$fp threads=$thr pid=$pid"
