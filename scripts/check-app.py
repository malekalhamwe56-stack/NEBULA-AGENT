#!/usr/bin/env python3
"""Checks a built Nebula.app for the things Apple rejects after an upload.

Usage: check-app.py path/to/Nebula.app
"""
import pathlib
import plistlib
import subprocess
import sys

app = pathlib.Path(sys.argv[1])
problems = []
info = plistlib.loads((app / "Info.plist").read_bytes())
symbols = set(subprocess.run(["nm", "-u", app / info["CFBundleExecutable"]], capture_output=True, text=True, check=True).stdout.split())

# Every sensitive API the program links needs a sentence that iOS can show.
PURPOSES = {
    "_OBJC_CLASS_$_AVCaptureDevice": "NSCameraUsageDescription",
    "_OBJC_CLASS_$_PHPhotoLibrary": "NSPhotoLibraryUsageDescription",
    "_OBJC_CLASS_$_CLLocationManager": "NSLocationWhenInUseUsageDescription",
    "_OBJC_CLASS_$_EKEventStore": "NSCalendarsFullAccessUsageDescription",
    "_OBJC_CLASS_$_CNContactStore": "NSContactsUsageDescription",
    "_OBJC_CLASS_$_SFSpeechRecognizer": "NSSpeechRecognitionUsageDescription",
    "_OBJC_CLASS_$_AVAudioEngine": "NSMicrophoneUsageDescription",
}
for symbol, key in PURPOSES.items():
    if symbol in symbols and not info.get(key):
        problems.append(f"{symbol.split('_')[-1]} is linked, but Info.plist has no {key}")

# Apple's "required reason" APIs must be declared in the privacy manifest.
REASONS = {
    "NSPrivacyAccessedAPICategoryUserDefaults": {"_OBJC_CLASS_$_NSUserDefaults"},
    "NSPrivacyAccessedAPICategoryDiskSpace": {"_statfs", "_fstatfs", "_statvfs", "_fstatvfs", "_NSURLVolumeAvailableCapacityForImportantUsageKey"},
    "NSPrivacyAccessedAPICategoryFileTimestamp": {
        "_stat", "_fstat", "_fstatat", "_lstat", "_getattrlist", "_NSURLContentModificationDateKey", "_NSFileModificationDate",
    },
    "NSPrivacyAccessedAPICategorySystemBootTime": {"_mach_absolute_time"},
}
manifest = app / "PrivacyInfo.xcprivacy"
if manifest.exists():
    declared = {entry["NSPrivacyAccessedAPIType"] for entry in plistlib.loads(manifest.read_bytes())["NSPrivacyAccessedAPITypes"]}
    for category, names in REASONS.items():
        used = sorted(names & symbols)
        print(f"{category}: {', '.join(used) or 'not linked'}")
        if used and category not in declared:
            problems.append(f"{category} is used ({', '.join(used)}) but not declared")
else:
    problems.append("PrivacyInfo.xcprivacy is missing from the app")

if not info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {}).get("CFBundleIconName"):
    problems.append("The app has no icon")
if "ITSAppUsesNonExemptEncryption" not in info:
    problems.append("The encryption question is not answered in Info.plist")

if problems:
    sys.exit("\n".join(f"error: {problem}" for problem in problems))
print("Nothing found that Apple would reject automatically")
