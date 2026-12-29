#!/bin/bash
# NotchMode build helper: lets Claude ask for a build/test while this window is open.
# Accepts only the fixed requests below. Stop with Ctrl+C.
cd "$(dirname "$0")"
echo "NotchMode dev loop running in $(pwd)"
echo "Leave this window open. Ctrl+C to stop."
while true; do
  if [[ -f .request ]]; then
    cmd=$(head -c 20 .request | tr -d '[:space:]'); rm -f .request
    {
      echo "=== $(date '+%F %T') request: $cmd"
      case "$cmd" in
        build) bash ./build.sh ;;
        probe) bash ./build.sh --probe ;;
        all)   bash ./build.sh --probe; echo; bash ./build.sh ;;
        diag)
          echo "## sw_vers"; sw_vers
          echo "## pmset -g"; /usr/bin/pmset -g
          echo "## pmset -g custom"; /usr/bin/pmset -g custom
          echo "## assertions"; /usr/bin/pmset -g assertions
          echo "## sudo rule check"
          /usr/bin/sudo -n -l /usr/bin/pmset -a disablesleep 1; echo "rc_on=$?"
          /usr/bin/sudo -n -l /usr/bin/pmset -a disablesleep 0; echo "rc_off=$?"
          echo "## sudoers.d"; ls -la /etc/sudoers.d
          echo "## batt"; /usr/bin/pmset -g batt
          echo "## NotchMode process"; pgrep -lf NotchMode
          echo "## sleep/wake log (last 48h)"
          /usr/bin/pmset -g log | grep -E "^20[0-9-]+ [0-9:]+ [+-][0-9]+ (Sleep|Wake|DarkWake|Clamshell|Assertions|Notification) " | tail -n 150
          echo "## app log"; /usr/bin/log show --last 1d --style compact --predicate 'process == "NotchMode"' 2>&1 | tail -n 60
          ;;
        log)   /usr/bin/log show --last 10m --style compact --predicate 'process == "NotchMode"' 2>&1 | tail -n 200 ;;
        *)     echo "unknown request" ;;
      esac
      echo "=== exit $?"
    } > .result.tmp 2>&1
    mv .result.tmp .result.log
    echo "$(date +%T)  done: $cmd"
  fi
  sleep 1
done
