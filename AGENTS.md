# Repository Guidelines

## Project Structure & Module Organization
All source lives under `gopro-demo/`. `gopro_demoApp.swift` boots the SwiftUI scene; `ContentView.swift` currently holds the demo UI and is the best starting point for previews. Place feature-specific views in subfolders (e.g., `Views/Camera/`) and keep shared models or services beside them under `Models/` or `Services/`. Store static imagery and colors in `Assets.xcassets`, using named groups per feature to keep lookups predictable. Configuration changes belong in `gopro_demo.entitlements`; document any new capability keys in your PR so other contributors can sync provisioning.

## Build, Test, and Development Commands
Use `open gopro-demo.xcodeproj` to launch the project in Xcode. For automated checks run `xcodebuild -scheme "gopro-demo" -configuration Debug build`. Distribution builds should use `xcodebuild -scheme "gopro-demo" -configuration Release archive` plus your export options. After building the Debug configuration, SwiftUI previews in `ContentView.swift` refresh with minimal rebuild time.

## Coding Style & Naming Conventions
Adhere to Swift 5.9 defaults: four-space indentation, `UpperCamelCase` for types, and `lowerCamelCase` for variables, functions, and asset identifiers. Keep view structs focused; extract reusable modifiers into extensions or helper views once chains exceed a few lines. Run Xcode’s built-in formatter (`Editor → Format → Re-Indent`) before committing. No external linting is configured yet, so favor compiler warnings as the source of truth.

## Testing Guidelines
Add an `XCTest` bundle named `gopro-demoTests` when introducing business logic or platform services. Create files as `FeatureNameTests.swift` and group them under a `Tests/` folder in the project navigator. Execute the suite with `xcodebuild -scheme "gopro-demo" -destination 'platform=iOS Simulator,name=iPhone 15' test`. Aim to cover stateful view models and side-effecting services; optional snapshot tests should live in a `Snapshots` subgroup for clarity.

## Commit & Pull Request Guidelines
The repository has no published Git history, so establish consistency now. Write imperative, present-tense subjects such as `Add camera preview layout`, and include a short body describing rationale or follow-up work. Reference tracked issues with `Refs #123` where relevant. Pull requests should outline the change, note manual test steps (simulator/device), attach screenshots or recordings for UI updates, and mention entitlement or provisioning adjustments. Request review from someone familiar with the touched SwiftUI views before merging.

## Security & Configuration Tips
Keep secrets outside source control by relying on Xcode build settings or ignored property lists. When adding entitlements or capabilities, double-check the Apple Developer portal configuration and link to any setup notes so other contributors can reproduce the environment.
