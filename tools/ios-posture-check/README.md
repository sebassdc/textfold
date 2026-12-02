# Duo posture checks

Open the Duo in the T3 Device panel. Use the device-bound command to open a paper and make the desired selection. Pass that command’s absolute path and a label visible in the current view.

```sh
uv run --no-project --with Pillow python tools/ios-posture-check/run.py \
  --agent-device "$AGENT_DEVICE" --bundle "$BUNDLE_ID" \
  --expect 'A river study' --output "$EVIDENCE_DIRECTORY"
```

The test keeps the current app foregrounded while changing the hinge and orientation. Each case records a fresh accessibility snapshot and screenshot. Inspect these for clipping, readable panes, correct source and note, and unobstructed controls. The automatic assertions cover foreground app, the supplied label and nonblank image only. The hinge response records the angle actually achieved. Snapshot window geometry can differ from native panel geometry. The iPhone Duo simulator supports upright portrait and both landscape orientations. For a partially open phone, identify a book or laptop arrangement from the actual fold division and placement of the panes.

Repeat with the keyboard showing, larger Dynamic Type and an active selection. Record the same note ID or selected source quotation before and after each transition. Run the signed release on hardware for physical reach and comfort, real VoiceOver, energy and sustained frame pacing.
