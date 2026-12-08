# Muse Approval Detector

<img src="icon.png" width="96" height="96" alt="A document with a green checkmark">

A small macOS helper that shows pending approvals in Meta Muse and can automatically approve matching Workday resume uploads while you watch.

## Build and run

Build with the Xcode Command Line Tools on macOS.

```sh
./build-macos.sh "$HOME/Applications/Muse Approval Detector.app"
```

1. Open the built app and enable **Muse Approval Detector** in **System Settings → Privacy & Security → Accessibility**. On macOS 27.2.1, look under **Device Control and Data Access**.
2. Open **Muse → Approvals** and leave the panel open.
3. Click the shield in the Mac menu bar and choose **Start Auto-Approval**. The app checks immediately and then about every 15 seconds. The menu shows its status and how many requests it approved this session. Choose **Stop Auto-Approval** or **Quit** to stop.

The app is signed for local use. After rebuilding, macOS may ask you to grant access again.

## What gets approved

The public source ships with an empty rule list. To enable **Start Auto-Approval**, edit `resumeUploadRules` in [MuseApprovalDetector.swift](MuseApprovalDetector.swift) before building. Add one rule per exact PDF, Workday host, workspace folder, and scheduled task. Copy those values from the request's details in Muse. If Muse uses an employer display name in the summary, add it to `siteNames`.

```swift
ResumeUploadRule(
    host: "example.wd1.myworkdayjobs.com",
    siteNames: ["Example Employer"],
    filename: "Resume.pdf",
    workspaceFolder: "workspace/resumes",
    scheduledTask: "Job Search"
)
```

For a matching request, the app uses **Allow once**, or **Allow** when Muse explicitly describes it as a one-time action. Other requests stay pending for review.

Email sending is controlled in Muse under **Permissions → Connectors → Gmail → Send emails**. Set it to **Deny** to block Gmail sends while allowing drafting separately.

## Implementation and limits

The app is written in Swift and uses AppKit and macOS Accessibility. Local builds contain the workspace and resume rules for their owner. The detector checks the information shown on the approval card. Verification of the PDF contents is outside its scope.

The build and matching logic have been tested locally. Live auto-approval remains unverified.
