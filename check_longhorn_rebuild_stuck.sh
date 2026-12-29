#!/bin/bash
# check_longhorn_rebuild_stuck.sh - Monitor Longhorn replicas stuck in WO/rebuilding state

WARN_SEC=3600    # 1 hour
CRIT_SEC=14400   # 4 hours

ENGINES_JSON=$(kubectl get engines.longhorn.io -n longhorn-system -o json 2>/dev/null)
if [ $? -ne 0 ] || [ -z "$ENGINES_JSON" ]; then
    echo "UNKNOWN: Could not fetch Longhorn engines via kubectl"
    exit 3
fi

NOW=$(date +%s)
STUCK_WARN=0
STUCK_CRIT=0
STUCK_WARN_LIST=""
STUCK_CRIT_LIST=""

# Use jq to extract WO replicas and their transition times
# Output format: vol_name transition_time
STUCK_DATA=$(echo "$ENGINES_JSON" | jq -r '
  .items[] | select(.status.replicaModeMap != null and .status.replicaTransitionTimeMap != null) |
  .metadata.labels.longhornvolume as $vol | 
  .status.replicaTransitionTimeMap as $times |
  .status.replicaModeMap | to_entries[] | select(.value == "WO") | .key as $rep | 
  $times[$rep] as $time | 
  if $time then ($vol + " " + $time) else empty end
')

while read -r vol trans_time; do
    [ -z "$vol" ] && continue
    # date -d works on GNU/Linux
    TRANS_TS=$(date -d "$trans_time" +%s 2>/dev/null)
    if [ -z "$TRANS_TS" ]; then continue; fi
    
    AGE=$((NOW - TRANS_TS))
    
    if [ "$AGE" -ge "$CRIT_SEC" ]; then
        STUCK_CRIT=$((STUCK_CRIT + 1))
        STUCK_CRIT_LIST="$STUCK_CRIT_LIST $vol($((AGE/3600))h!)"
    elif [ "$AGE" -ge "$WARN_SEC" ]; then
        STUCK_WARN=$((STUCK_WARN + 1))
        STUCK_WARN_LIST="$STUCK_WARN_LIST $vol($((AGE/3600))h)"
    fi
done <<< "$STUCK_DATA"

PERFDATA="stuck_warn=$STUCK_WARN;stuck_crit=$STUCK_CRIT"

# The warning and critical lists must stay separate: putting a >1h volume
# into the >4h CRITICAL line made the check output contradict its own count.
if [ "$STUCK_CRIT" -gt 0 ]; then
    if [ "$STUCK_CRIT" -eq 1 ]; then CRIT_NOUN="replica"; else CRIT_NOUN="replicas"; fi
    MSG="CRITICAL: $STUCK_CRIT $CRIT_NOUN rebuilding for >4h:$STUCK_CRIT_LIST"
    if [ "$STUCK_WARN" -gt 0 ]; then
        if [ "$STUCK_WARN" -eq 1 ]; then WARN_NOUN="replica"; else WARN_NOUN="replicas"; fi
        MSG="$MSG; also $STUCK_WARN $WARN_NOUN rebuilding for >1h:$STUCK_WARN_LIST"
    fi
    echo "$MSG | $PERFDATA"
    exit 2
fi

if [ "$STUCK_WARN" -gt 0 ]; then
    if [ "$STUCK_WARN" -eq 1 ]; then WARN_NOUN="replica"; else WARN_NOUN="replicas"; fi
    echo "WARNING: $STUCK_WARN $WARN_NOUN rebuilding for >1h:$STUCK_WARN_LIST | $PERFDATA"
    exit 1
fi

echo "OK: No stuck Longhorn rebuilds detected | $PERFDATA"
exit 0
