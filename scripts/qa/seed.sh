#!/bin/bash
# bash · seed.sh · stock simulator on a clean hosted runner, generated UI samples only.
set -euo pipefail
[[ "$EDITOR_CI_HOST" == github-hosted && ( "$QA_LANE" == simulator || "$QA_LANE" == provider || "$QA_LANE" == presentation || "$QA_LANE" == places || "$QA_LANE" == reconnect ) && "$EDITOR_REMOTE_QA" == 1 ]]
device="$1"
bundle="$2"
root="$(xcrun simctl get_app_container "$device" "$bundle" data)"
[[ -d "$root" && "$root" == */CoreSimulator/Devices/*/data/Containers/Data/Application/* ]]
stage="$QA_PRIVATE/picker"
mkdir -p "$stage" "$root/Documents"
if [[ "$QA_LANE" == presentation ]]; then
  if [[ "$QA_HOST" == macos-15 ]]; then
    ffmpeg -nostdin -loglevel error -n -f lavfi -i 'color=c=0x52459c:s=1080x1920:r=30:d=6' -f lavfi -i 'sine=frequency=880:sample_rate=48000:duration=6' -filter:v 'drawbox=x=206:y=488:w=668:h=944:color=0x64e8b0:t=74' -c:v libx265 -preset ultrafast -x265-params log-level=error:pools=2 -tag:v hvc1 -pix_fmt yuv420p -c:a aac -b:a 128k -metadata creation_time="$(date -u +%FT%TZ)" -movflags +faststart "$QA_PRIVATE/Sample.mov"
    cp -n "$QA_PRIVATE/Sample.mov" "$root/Documents/"
  else
    ffmpeg -nostdin -loglevel error -n -f lavfi -i 'color=c=0x52459c:s=576x1024:r=30:d=6' -f lavfi -i 'sine=frequency=880:sample_rate=48000:duration=6' -filter:v 'drawbox=x=110:y=260:w=356:h=504:color=0x64e8b0:t=40' -c:v libx264 -pix_fmt yuv420p -c:a aac -b:a 128k -metadata creation_time="$(date -u +%FT%TZ)" -movflags +faststart "$QA_PRIVATE/Sample.mp4"
    cp -n "$QA_PRIVATE/Sample.mp4" "$root/Documents/"
  fi
  exit 0
fi
ffmpeg -nostdin -loglevel error -n -f lavfi -i 'gradients=s=1125x2436:r=1:c0=0x204372:c1=0x72e3cb:x0=0:y0=2436:x1=1125:y1=0:seed=102' -vf 'drawbox=x=110:y=800:w=905:h=870:color=0xedcc87:t=60' -frames:v 1 "$stage/Canvas.png"
ffmpeg -nostdin -loglevel error -n -f lavfi -i 'color=c=0x52459c:s=576x1024:r=30:d=6' -f lavfi -i 'sine=frequency=880:sample_rate=48000:duration=6' -filter:v 'drawbox=x=110:y=260:w=356:h=504:color=0x64e8b0:t=40,fade=in:0:12,fade=out:165:15' -c:v libx264 -pix_fmt yuv420p -c:a aac -b:a 128k -metadata creation_time="$(date -u +%FT%TZ)" -movflags +faststart "$stage/Motion.mp4"
cp -n "$stage/Canvas.png" "$stage/Motion.mp4" "$root/Documents/"
xcrun simctl addmedia "$device" "$stage/Canvas.png" "$stage/Motion.mp4"
echo "QA_ACT added-media"
