# Muse Approval Detector

<img src="icon.png" width="96" height="96" alt="A document with a green checkmark">

A small macOS helper that shows pending approvals in Meta Muse and can automatically approve matching Workday resume uploads while you watch.

## Setup

1. If you have a local build, move **Muse Approval Detector.app** to **Applications**.
2. Enable **Muse Approval Detector** in **System Settings → Privacy & Security → Accessibility**. On macOS 27.2.1, look under **Device Control and Data Access**.
3. Open **Muse → Approvals** and leave the panel open.
4. Open **Muse Approval Detector**. Use **Check Again** to review requests, or click **Start Watching** to enable automatic approvals. Click **Stop Watching** or close the window to stop.

## What gets approved

The watcher checks about every 15 seconds. It looks for a single employer-specific resume PDF on a pending Browser card and checks the filename, workspace path, and exact HTTPS destination. The rule covers a fixed set of configured Workday sites. It uses **Allow once**, or **Allow** when Muse explicitly identifies it as a one-time action. Other requests stay pending for review.

Email sending is controlled in Muse under **Permissions → Connectors → Gmail → Send emails**. Set it to **Deny** to block Gmail sends while allowing drafting separately.

## Implementation and limits

The app is written in Swift and uses AppKit and macOS Accessibility. Local builds contain the workspace and resume rules for their owner. The detector checks the information shown on the approval card. Verification of the PDF contents is outside its scope.

The app bundle and matching rules have been tested locally. Live automatic approval in the latest build is still unverified.
