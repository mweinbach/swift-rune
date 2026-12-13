#if os(Windows)
import Foundation
import WinSDK

extension InspectionOutput {
    /// Hold all directory handles without FILE_SHARE_DELETE until the last
    /// write so an ancestor cannot be renamed into a reparse path mid-copy.
    private func withDirectory(create: Bool, _ body: (String) throws -> Void) throws {
        var path = root.path
        var held: [HANDLE] = []
        defer { for handle in held.reversed() { _ = CloseHandle(handle) } }
        for segment in [""] + parents {
            if !segment.isEmpty {
                path = (path as NSString).appendingPathComponent(segment)
                if create && !path.withCString(encodedAs: UTF16.self, { CreateDirectoryW($0, nil) }) &&
                    GetLastError() != DWORD(ERROR_ALREADY_EXISTS) {
                    throw InspectionFailure.diagnostic("\(method) failed to create directory \(path)")
                }
            }
            let handle = path.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(FILE_READ_ATTRIBUTES), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil,
                            DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS), nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else {
                if !create && [DWORD(ERROR_PATH_NOT_FOUND), DWORD(ERROR_FILE_NOT_FOUND)].contains(GetLastError()) { return }
                throw InspectionFailure.diagnostic("\(method) failed to inspect \(path)")
            }
            held.append(handle)
            var info = BY_HANDLE_FILE_INFORMATION()
            guard GetFileInformationByHandle(handle, &info),
                  info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0,
                  info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) == 0 else {
                throw InspectionFailure.diagnostic("\(method) refuses links or non-directory paths")
            }
        }
        try body((path as NSString).appendingPathComponent(leaf))
    }

    func check() throws {
        try withDirectory(create: false) { path in
            let attributes = path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
            guard attributes == INVALID_FILE_ATTRIBUTES && GetLastError() == DWORD(ERROR_FILE_NOT_FOUND) else {
                throw InspectionFailure.diagnostic("\(method) refuses to overwrite existing file \(original)")
            }
        }
    }

    func create(_ body: (_ sink: (Data) throws -> Void) throws -> Void) throws {
        try withDirectory(create: true) { path in
            let handle = path.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_WRITE) | DWORD(DELETE), 0, nil, DWORD(CREATE_NEW),
                            DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else {
                throw InspectionFailure.diagnostic("\(method) cannot exclusively create \(original)")
            }
            defer { _ = CloseHandle(handle) }
            do {
                try body { bytes in
                    try bytes.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { return }
                        var cursor = 0
                        while cursor < raw.count {
                            var written: DWORD = 0
                            guard WriteFile(handle, base.advanced(by: cursor), DWORD(min(65_536, raw.count - cursor)),
                                            &written, nil), written > 0 else {
                                throw InspectionFailure.diagnostic("\(method) failed to write \(original)")
                            }
                            cursor += Int(written)
                        }
                    }
                }
            } catch {
                var disposition = FILE_DISPOSITION_INFO()
                disposition.DeleteFile = true
                _ = SetFileInformationByHandle(handle, FileDispositionInfo, &disposition, DWORD(MemoryLayout.size(ofValue: disposition)))
                throw error
            }
        }
    }
}
#endif
