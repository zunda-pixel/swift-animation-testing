#!/bin/zsh
D=BA31F394-D83D-4CD2-B4FB-743A7F813724
mkdir -p $SCRATCH/overhead
for i in 1 2 3 4 5 6 7 8; do for s in 0 1; do
  C=$(xcrun simctl get_app_container $D com.example.SidebarChatApp data)
  rm -f $C/tmp/poc-trace.json
  SIMCTL_CHILD_POC_MODE=1 SIMCTL_CHILD_POC_SAMPLING=$s xcrun simctl launch --terminate-running-process $D com.example.SidebarChatApp >/dev/null
  for k in $(seq 1 30); do [ -f $C/tmp/poc-trace.json ] && break; sleep 0.5; done
  sleep 0.5
  cp $C/tmp/poc-trace.json $SCRATCH/overhead/s$s-$i.json
done; done
