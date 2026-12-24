// Sources/Steep/App/main.swift
import AppKit

// The delegate is set before NSApplicationMain so it exists for
// applicationWillFinishLaunching, where fonts and the document controller are
// installed. NSApplicationMain then loads MainMenu.xib (NSMainNibFile), which
// holds the menu bar only. NSApplication.delegate is weak; this global keeps
// the delegate alive.
// Settings move first, because AppDelegate's stores read them as it is created.
// The test host shares the owner's bundle id, so it must not spend the one-time copy.
if !AppDelegate.isRunningTests { SettingsMigration.runIfNeeded() }
let appDelegate = AppDelegate()
NSApplication.shared.delegate = appDelegate
_ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
