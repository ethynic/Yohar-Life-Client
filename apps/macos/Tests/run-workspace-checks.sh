#!/bin/bash
set -euo pipefail

cd -- "$(dirname -- "$0")/../../.."
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/yohar-macos-checks.XXXXXXXX")
trap 'rm -rf -- "$test_dir"' EXIT
target="$(uname -m)-apple-macosx14.0"

workspace_sources=(
    apps/macos/Sources/AppAppearance.swift
    apps/macos/Sources/CloudTaskModelClient.swift
    apps/macos/Sources/MainTaskConversation.swift
    apps/macos/Sources/SpeechLevel.swift
    apps/macos/Sources/TaskData.swift
    apps/macos/Sources/TaskIntake.swift
    apps/macos/Sources/TaskModelKeyFile.swift
    apps/macos/Sources/TaskModelSettings.swift
    apps/macos/Sources/TaskReminders.swift
    apps/macos/Sources/TaskTags.swift
    apps/macos/Sources/TaskWorkspace.swift
    apps/macos/Sources/TodayRecommendations.swift
    apps/macos/Sources/UserMemory.swift
    apps/macos/Sources/UserMemoryAgent.swift
    apps/shared/ScopedTaskAssistant.swift
    apps/shared/TaskConversation.swift
)

for check in TodayWorkspaceChecks TaskDetailWorkspaceChecks TaskAssistantWorkspaceChecks MainTaskConversationChecks; do
    xcrun swiftc -swift-version 6 -target "$target" -module-cache-path "$test_dir/cache" \
        "${workspace_sources[@]}" "apps/macos/Tests/$check.swift" -o "$test_dir/$check"
    "$test_dir/$check"
done

xcrun swiftc -swift-version 6 -D DEBUG -target "$target" -module-cache-path "$test_dir/cache" \
    apps/macos/Sources/TodayWeather.swift apps/macos/Tests/TodayWeatherChecks.swift \
    -o "$test_dir/TodayWeatherChecks"
"$test_dir/TodayWeatherChecks"
