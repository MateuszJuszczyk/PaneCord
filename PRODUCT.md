# PaneCord

Native macOS Discord client, free and open source (GPL-3.0), built with Rust core and SwiftUI/AppKit. Target macOS 26+ on Apple Silicon and Intel (universal). No paywall or telemetry. The user's explicit direction is a restrained Liquid Glass interface with light, dark and system appearance, with neutral defaults. Optional accent choices and glass/opaque backgrounds are now supported; broader theme and local extension work is explicitly authorized by the user.

The current work is an extension of the existing app: functional Discord sign-in and authenticated chat. Sign-in uses a QR code approved in Discord's mobile app; sessions are saved in the macOS Keychain. The sign-in surface is an Operate surface: success means entering the user's real account, with understandable pending, expired and failure states. These requirements come from the user's brief and the existing plan, without a new visual identity exercise.
