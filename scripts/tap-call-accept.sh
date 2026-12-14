#!/bin/zsh
# For mobile/integration_test/call_live_test.dart "closed app" on the Android emulator (Pixel 7 layout): once the web
# side has dialled (its log, from scripts/call-answer.mjs, shows "outgoing") and the phone shows its incoming-call
# notification, opens the notification shade and taps Answer. Also keeps granting the microphone and notifications,
# because `flutter test` reinstalls the app. (uiautomator dumps go stale while the call screen animates, so the
# button is tapped by position: ANSWER_XY, default "773 856", the top notification's Answer on a 1080×2400 screen.)
# Usage: scripts/tap-call-accept.sh <web log>
LOG=$1; A=${ADB:-adb}; PKG=ai.mira.app; XY=(${=ANSWER_XY:-773 856})
for i in $(seq 1 150); do
  $A shell pm grant $PKG android.permission.RECORD_AUDIO 2>/dev/null
  $A shell pm grant $PKG android.permission.POST_NOTIFICATIONS 2>/dev/null
  grep -q "outgoing" "$LOG" 2>/dev/null && break
  sleep 2
done
sleep 8 # the test sees the call placed and shows the push
$A shell cmd statusbar expand-notifications; sleep 2
$A shell input tap ${XY[1]} ${XY[2]}
echo "tapped Answer at ${XY[*]}"
