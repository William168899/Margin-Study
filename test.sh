#!/bin/bash
# Compile the five standalone checks with the local Mac SDK.
set -euo pipefail
cd "$(dirname "$0")"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/margin-study-tests.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT

common=(Sources/PrintedMath.swift Sources/QuestionImage.swift Sources/Tutor.swift Sources/PracticeProvider.swift Sources/ChatGPT*.swift)
run_check() {
    local name="$1"
    shift
    printf '\nRunning %s\n' "$name"
    xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library \
        -module-cache-path "$scratch/modules" "${common[@]}" "$@" \
        "Tests/$name.swift" -o "$scratch/$name"
    "$scratch/$name"
}

run_check MenuChecks Sources/MathNotation.swift Sources/MenuAnswer.swift
run_check ArithmeticChecks
run_check WindowCaptureChecks Sources/PreviewCapture.swift
run_check ReadingChecks -O Sources/PreviewCapture.swift
run_check ChatGPTChecks
