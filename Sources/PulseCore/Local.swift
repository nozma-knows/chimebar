import Foundation
import SQLite3

enum ReadError: Error { case unavailable, invalid }

struct Database {
    let handle: OpaquePointer

    static func read<T>(_ file: URL, _ body: (Database) throws -> T) throws -> T {
        var pointer: OpaquePointer?
        let rc = sqlite3_open_v2(file.path, &pointer, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        defer { sqlite3_close(pointer) }
        guard rc == SQLITE_OK, let pointer else { throw ReadError.unavailable }
        sqlite3_busy_timeout(pointer, 150)
        sqlite3_exec(pointer, "PRAGMA query_only=ON; BEGIN", nil, nil, nil)
        return try body(Database(handle: pointer))
    }

    func rows(_ sql: String, _ body: ([String?]) -> Void) throws {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw ReadError.invalid }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                body((0..<sqlite3_column_count(statement)).map {
                    sqlite3_column_text(statement, $0).map { String(cString: $0) }
                })
            case SQLITE_DONE: return
            default: throw ReadError.unavailable
            }
        }
    }
}

enum Local {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static func command(_ url: URL, _ arguments: [String]) throws -> Data {
        #if APP_STORE
        throw ReadError.unavailable
        #else
        let process = Process(), pipe = Pipe()
        process.executableURL = url
        process.currentDirectoryURL = home
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = home.path + "/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["DISABLE_TELEMETRY"] = "1"
        env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        process.environment = env
        try process.run()
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 4, execute: timeout)
        defer { timeout.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ReadError.unavailable }
        return data
        #endif
    }
}
