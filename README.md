# Muse Approval Detector

<img src="icon.png" width="96" height="96" alt="A document with a green checkmark">

A macOS menu bar app that automatically approves matching resume uploads in Meta Muse while it is running.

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

The app supports recruiting portals on Workday, Greenhouse, Lever, Ashby, SmartRecruiters, Workable, RippleHire, iCIMS, Wellfound, Internshala, and insiderOne. To add a direct employer site, put its exact hostname in `additionalCareerHosts` in [MuseApprovalDetector.swift](MuseApprovalDetector.swift).

The public source ships with auto-approval disabled. Before building, set the filename prefix and workspace folder shown in your Muse request. For scheduled job searches, add their exact titles to `allowedJobTasks`.

```swift
private let resumeFilenamePrefix: String? = "Applicant-Resume"
private let resumeWorkspaceFolder: String? = "workspace/resumes"
private let allowedJobTasks: Set<String> = ["Job Search"]
```

The app checks for one PDF with the configured prefix in the configured folder. It checks that Muse displays the same HTTPS destination as the recruiting hostname. It uses **Allow once**, or **Allow** when Muse explicitly describes it as a one-time action. Other requests stay pending for review.

Email sending is controlled in Muse under **Permissions → Connectors → Gmail → Send emails**. Set it to **Deny** to block Gmail sends while allowing drafting separately.

## Implementation and limits

The app is written in Swift and uses AppKit and macOS Accessibility. Local builds contain the workspace and resume rules for their owner. The detector checks the information shown on the approval card. Verification of the PDF contents is outside its scope.

The build and matching logic have been tested locally. Live auto-approval remains unverified.
