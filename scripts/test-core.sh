#!/usr/bin/env bash
# Run the deterministic core tests using only Swift and Foundation. This fallback
# compiles OpenAwayCore and Tests/OpenAwayCoreTests with per-file isolation on Macs
# whose Command Line Tools do not include XCTest. Use `swift test` with full Xcode
# installed for XCTest. To choose the standalone tools explicitly, prefix this
# command with DEVELOPER_DIR=/Library/Developer/CommandLineTools.
set -euo pipefail

PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/openaway-core-tests.XXXXXX")"
trap 'rm -rf "$TEST_WORK_DIR"' EXIT

python3 - "$PROJECT_ROOT" "$TEST_WORK_DIR" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
work = Path(sys.argv[2])

shim = r'''
import Darwin
import Foundation

private let assertionLock = NSLock()
private var recordedAssertions = 0

public func _openAwayAssertionCount() -> Int {
    assertionLock.lock()
    defer { assertionLock.unlock() }
    return recordedAssertions
}

private func countAssertion() {
    assertionLock.lock()
    recordedAssertions += 1
    assertionLock.unlock()
}

private func failTest(_ message: String, file: StaticString, line: UInt) -> Never {
    fputs("FAIL: \(message) at \(file):\(line)\n", stderr)
    exit(EXIT_FAILURE)
}

private func formatFailure(_ detail: String, _ message: () -> String) -> String {
    let custom = message()
    return custom.isEmpty ? detail : "\(detail) — \(custom)"
}

open class XCTestCase {
    public required init() {}
    open func setUp() {}
    open func tearDown() {}
    open func setUpWithError() throws {}
    open func tearDownWithError() throws {}
}

public func XCTAssertEqual<T: Equatable>(
    _ actual: T, _ expected: T, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    countAssertion()
    if actual != expected {
        failTest(formatFailure("Expected \(expected), received \(actual)", message), file: file, line: line)
    }
}

public func XCTAssertEqual<T: FloatingPoint>(
    _ actual: T, _ expected: T, accuracy: T, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    countAssertion()
    if !(abs(actual - expected) <= accuracy) {
        failTest(formatFailure("Expected \(expected) ± \(accuracy), received \(actual)", message), file: file, line: line)
    }
}

public func XCTAssertNotEqual<T: Equatable>(
    _ actual: T, _ expected: T, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    countAssertion()
    if actual == expected {
        failTest(formatFailure("Expected value not equal to \(expected)", message), file: file, line: line)
    }
}

public func XCTAssertTrue(
    _ actual: Bool, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    countAssertion()
    if !actual { failTest(formatFailure("Expected true", message), file: file, line: line) }
}

public func XCTAssertFalse(
    _ actual: Bool, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    countAssertion()
    if actual { failTest(formatFailure("Expected false", message), file: file, line: line) }
}

public func XCTAssertNil<T>(
    _ actual: T?, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    countAssertion()
    if actual != nil { failTest(formatFailure("Expected nil, received \(String(describing: actual))", message), file: file, line: line) }
}

public func XCTAssertNotNil<T>(
    _ actual: T?, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    countAssertion()
    if actual == nil { failTest(formatFailure("Expected non-nil value", message), file: file, line: line) }
}

public func XCTAssertGreaterThan<T: Comparable>(
    _ lhs: T, _ rhs: T, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    countAssertion()
    if !(lhs > rhs) { failTest(formatFailure("Expected \(lhs) > \(rhs)", message), file: file, line: line) }
}

public func XCTAssertGreaterThanOrEqual<T: Comparable>(
    _ lhs: T, _ rhs: T, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    countAssertion()
    if !(lhs >= rhs) { failTest(formatFailure("Expected \(lhs) >= \(rhs)", message), file: file, line: line) }
}

public func XCTAssertLessThan<T: Comparable>(
    _ lhs: T, _ rhs: T, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    countAssertion()
    if !(lhs < rhs) { failTest(formatFailure("Expected \(lhs) < \(rhs)", message), file: file, line: line) }
}

public func XCTAssertLessThanOrEqual<T: Comparable>(
    _ lhs: T, _ rhs: T, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    countAssertion()
    if !(lhs <= rhs) { failTest(formatFailure("Expected \(lhs) <= \(rhs)", message), file: file, line: line) }
}

public func XCTAssertThrowsError<T>(
    _ expression: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line, _ errorHandler: (Error) -> Void = { _ in }
) {
    countAssertion()
    do {
        _ = try expression()
        failTest(formatFailure("Expected expression to throw", message), file: file, line: line)
    } catch {
        errorHandler(error)
    }
}

public func XCTAssertNoThrow<T>(
    _ expression: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    countAssertion()
    do {
        _ = try expression()
    } catch {
        failTest(formatFailure("Unexpected error: \(error)", message), file: file, line: line)
    }
}

public func XCTUnwrap<T>(
    _ expression: @autoclosure () throws -> T?, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) throws -> T {
    countAssertion()
    guard let value = try expression() else {
        failTest(formatFailure("Expected non-nil value", message), file: file, line: line)
    }
    return value
}

public func XCTFail(_ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    failTest(message.isEmpty ? "XCTFail" : message, file: file, line: line)
}
'''

def strip_comments_and_strings(text: str) -> str:
    """Replace comments and string literals (including nested interpolations) with spaces."""
    out: list[str] = []
    n = len(text)

    def emit_spaces(segment: str) -> None:
        for ch in segment:
            out.append("\n" if ch == "\n" else " ")

    def consume_line_comment(i: int) -> int:
        out.append("  ")
        i += 2
        while i < n and text[i] != "\n":
            out.append(" ")
            i += 1
        return i

    def consume_block_comment(i: int) -> int:
        depth = 1
        out.append("  ")
        i += 2
        while i < n and depth > 0:
            if text[i : i + 2] == "/*":
                depth += 1
                out.append("  ")
                i += 2
            elif text[i : i + 2] == "*/":
                depth -= 1
                out.append("  ")
                i += 2
            else:
                out.append("\n" if text[i] == "\n" else " ")
                i += 1
        return i

    def consume_interpolation(i: int) -> int:
        paren_depth = 1
        while i < n and paren_depth > 0:
            ch = text[i]
            nxt = text[i + 1] if i + 1 < n else ""
            if ch == "/" and nxt == "/":
                i = consume_line_comment(i)
            elif ch == "/" and nxt == "*":
                i = consume_block_comment(i)
            elif ch == "#":
                m = re.match(r'(#+)("""|")', text[i:])
                if m:
                    i = consume_string(i, len(m.group(1)), m.group(2))
                else:
                    out.append(" ")
                    i += 1
            elif ch == '"':
                quote = '"""' if text.startswith('"""', i) else '"'
                i = consume_string(i, 0, quote)
            elif ch == "(":
                paren_depth += 1
                out.append(" ")
                i += 1
            elif ch == ")":
                paren_depth -= 1
                out.append(" ")
                i += 1
            else:
                out.append("\n" if ch == "\n" else " ")
                i += 1
        return i

    def consume_string(i: int, hashes: int, quote: str) -> int:
        start_len = hashes + len(quote)
        end_tok = quote + ("#" * hashes)
        interp_tok = "\\" + ("#" * hashes) + "("
        escape_tok = "\\" + ("#" * hashes)
        emit_spaces(text[i : i + start_len])
        i += start_len
        while i < n and not text.startswith(end_tok, i):
            if text.startswith(interp_tok, i):
                emit_spaces(interp_tok)
                i += len(interp_tok)
                i = consume_interpolation(i)
            elif text.startswith(escape_tok, i) and i + len(escape_tok) < n:
                emit_spaces(text[i : i + len(escape_tok) + 1])
                i += len(escape_tok) + 1
            elif quote == '"' and text[i] == "\n":
                out.append("\n")
                i += 1
                return i
            else:
                out.append("\n" if text[i] == "\n" else " ")
                i += 1
        if text.startswith(end_tok, i):
            emit_spaces(end_tok)
            i += len(end_tok)
        return i

    i = 0
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if ch == "/" and nxt == "/":
            i = consume_line_comment(i)
        elif ch == "/" and nxt == "*":
            i = consume_block_comment(i)
        elif ch == "#":
            m = re.match(r'(#+)("""|")', text[i:])
            if m:
                i = consume_string(i, len(m.group(1)), m.group(2))
            else:
                out.append(ch)
                i += 1
        elif ch == '"':
            quote = '"""' if text.startswith('"""', i) else '"'
            i = consume_string(i, 0, quote)
        else:
            out.append(ch)
            i += 1
    return "".join(out)

def matching_brace(text: str, open_index: int) -> int:
    depth = 0
    for idx in range(open_index, len(text)):
        if text[idx] == "{":
            depth += 1
        elif text[idx] == "}":
            depth -= 1
            if depth == 0:
                return idx
    raise SystemExit("Unbalanced braces while parsing test class")

def top_level_test_methods(class_body: str) -> list[tuple[str, bool, bool]]:
    methods = []
    depth = 0
    i = 0
    n = len(class_body)
    pattern = re.compile(r"\bfunc\s+(test[A-Za-z0-9_]*)\s*\(\s*\)\s*(?:(async)\s*)?(?:(throws)\b)?")
    while i < n:
        ch = class_body[i]
        if ch == "{":
            depth += 1
            i += 1
        elif ch == "}":
            depth -= 1
            i += 1
        elif depth == 0:
            m = pattern.match(class_body, i)
            if m:
                prefix = class_body[max(0, i - 32) : i]
                if not re.search(r"\b(?:private|fileprivate)\s+$", prefix):
                    methods.append((m.group(1), bool(m.group(2)), bool(m.group(3))))
                i = m.end()
            else:
                i += 1
        else:
            i += 1
    return methods

test_sources = sorted((root / "Tests/OpenAwayCoreTests").rglob("*.swift"))
if not test_sources:
    raise SystemExit("No core test files found.")

invocations = []
for source in test_sources:
    cleaned = strip_comments_and_strings(source.read_text())
    classes = list(re.finditer(r"\bclass\s+(\w+)\s*:\s*[^{]*\bXCTestCase\b[^{]*\{", cleaned))
    if not classes:
        raise SystemExit(f"Cannot discover a test class in {source}")
    file_methods = 0
    for match in classes:
        class_name = match.group(1)
        body_start = match.end() - 1
        body_end = matching_brace(cleaned, body_start)
        methods = top_level_test_methods(cleaned[body_start + 1 : body_end])
        file_methods += len(methods)
        for method_name, is_async, is_throws in methods:
            call = f'{"try " if is_throws else ""}{"await " if is_async else ""}instance.{method_name}()'
            invocations.append(
                f'''        do {{
            let instance = {class_name}()
            instance.setUp()
            defer {{ instance.tearDown() }}
            do {{
                try instance.setUpWithError()
                {call}
            }} catch {{
                try? instance.tearDownWithError()
                throw error
            }}
            try instance.tearDownWithError()
        }} catch {{
            fputs("FAIL: {class_name}.{method_name} threw \\(error)\\n", stderr)
            exit(EXIT_FAILURE)
        }}'''
            )
    if file_methods == 0:
        raise SystemExit(f"No test methods discovered in {source}")

(work / "XCTest.swift").write_text(shim)
runner = f'''import Darwin
import Foundation
import XCTest

@main
enum CoreTestRunner {{
    @MainActor
    static func main() async {{
{chr(10).join(invocations)}
        print("PASS: {len(invocations)} core test cases, \\(_openAwayAssertionCount()) assertions (Foundation fallback runner).")
    }}
}}
'''
(work / "TestMain.swift").write_text(runner)
PY

SDK="$(xcrun --sdk macosx --show-sdk-path)"
ARCH="$(uname -m)"
TARGET="$ARCH-apple-macos13.0"
MODULE_CACHE="$PROJECT_ROOT/.build/ModuleCache"
mkdir -p "$MODULE_CACHE"

CORE_SOURCES=()
while IFS= read -r -d '' file; do
    CORE_SOURCES+=("$file")
done < <(find "$PROJECT_ROOT/Sources/OpenAwayCore" -type f -name '*.swift' -print0 | LC_ALL=C sort -z)

TEST_SOURCES=()
while IFS= read -r -d '' file; do
    TEST_SOURCES+=("$file")
done < <(find "$PROJECT_ROOT/Tests/OpenAwayCoreTests" -type f -name '*.swift' -print0 | LC_ALL=C sort -z)

xcrun swiftc -parse-as-library -whole-module-optimization -module-name XCTest \
    -sdk "$SDK" -target "$TARGET" -module-cache-path "$MODULE_CACHE" \
    -emit-module -emit-module-path "$TEST_WORK_DIR/XCTest.swiftmodule" \
    -emit-library -Xlinker -install_name -Xlinker "@rpath/libXCTest.dylib" \
    "$TEST_WORK_DIR/XCTest.swift" -o "$TEST_WORK_DIR/libXCTest.dylib"

xcrun swiftc -parse-as-library -whole-module-optimization -enable-testing -module-name OpenAwayCore \
    -sdk "$SDK" -target "$TARGET" -module-cache-path "$MODULE_CACHE" \
    -emit-module -emit-module-path "$TEST_WORK_DIR/OpenAwayCore.swiftmodule" \
    -emit-library -Xlinker -install_name -Xlinker "@rpath/libOpenAwayCore.dylib" \
    "${CORE_SOURCES[@]}" -o "$TEST_WORK_DIR/libOpenAwayCore.dylib"

xcrun swiftc -parse-as-library -module-name OpenAwayCoreTests \
    -sdk "$SDK" -target "$TARGET" -module-cache-path "$MODULE_CACHE" \
    -I "$TEST_WORK_DIR" -L "$TEST_WORK_DIR" -lXCTest -lOpenAwayCore \
    -Xlinker -rpath -Xlinker "$TEST_WORK_DIR" \
    "${TEST_SOURCES[@]}" "$TEST_WORK_DIR/TestMain.swift" -o "$TEST_WORK_DIR/CoreTests"

"$TEST_WORK_DIR/CoreTests"
