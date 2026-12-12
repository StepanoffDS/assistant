#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
output="$PWD/.build"
mkdir -p "$output/ModuleCache"
swiftc -swift-version 6 -warnings-as-errors -parse-as-library \
    -module-cache-path "$output/ModuleCache" \
    -Xcc "-fmodules-cache-path=$output/ModuleCache" \
    Sources/Obsidian/ObsidianFolderConnection.swift Sources/Sections/Workouts/WorkoutJournal.swift \
    Sources/Sections/Workouts/WorkoutForm.swift Tests/JournalChecks.swift -o "$output/JournalChecks"
workout_status=0
"$output/JournalChecks" "$@" || workout_status=$?

swiftc -swift-version 6 -warnings-as-errors -parse-as-library \
    -module-cache-path "$output/ModuleCache" \
    -Xcc "-fmodules-cache-path=$output/ModuleCache" \
    Sources/Obsidian/ObsidianFolderConnection.swift Sources/Sections/Workouts/WorkoutJournal.swift \
    Sources/Sections/Pomodoro/PomodoroTimer.swift Sources/Sections/Pomodoro/PomodoroJournal.swift \
    Tests/PomodoroChecks.swift -o "$output/PomodoroChecks"
"$output/PomodoroChecks"
exit "$workout_status"
