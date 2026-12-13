import Foundation
import Darwin

enum POSIXIdentityResolver {
    private static let lookupLock = NSLock()
    private static var userCache: [uid_t: String] = [:]
    private static var groupCache: [gid_t: String] = [:]
    private static let fallbackUsers: [Int32: String] = [
        -2: "nobody",
         0: "root",
         1: "daemon",
        24: "_networkd",
        25: "_wireless",
        34: "_neagent",
        64: "_securityd",
        65: "_mdnsresponder",
        75: "_sshd",
        98: "_ftp",
        99: "_unknown",
       241: "_distnote",
       245: "_astris",
       501: "mobile"
    ]
    // The baseline iPhone group database (group.iPhone). Runtime getgrgid()
    // and /etc/group results still take precedence over this fallback table.
    private static let fallbackGroups: [Int32: String] = [
        -2: "nobody", -1: "nogroup", 0: "wheel", 1: "daemon",
         2: "kmem", 3: "sys", 4: "tty", 5: "operator", 6: "mail",
         7: "bin", 8: "procview", 9: "procmod", 10: "owner", 12: "everyone",
        16: "group", 20: "staff", 24: "_networkd", 25: "_wireless",
        26: "_lp", 27: "_postfix", 28: "_postdrop", 29: "certusers",
        30: "_keytabusers", 34: "_neagent", 45: "utmp", 50: "authedusers",
        51: "interactusers", 52: "netusers", 53: "consoleusers", 54: "_mcxalr",
        58: "_serialnumberd", 59: "_devdocs", 60: "_sandbox", 61: "localaccounts",
        62: "netaccounts", 64: "_securityd", 65: "_mdnsresponder", 66: "_uucp",
        67: "_ard", 68: "dialer", 69: "network", 70: "_www", 72: "_cvs",
        73: "_svn", 74: "_mysql", 75: "_sshd", 76: "_qtss", 78: "_mailman",
        79: "_appserverusr", 80: "admin", 81: "_appserveradm", 82: "_clamav",
        83: "_amavisd", 84: "_jabber", 87: "_appowner", 88: "_windowserver",
        89: "_spotlight", 90: "accessibility", 91: "_tokend", 92: "_securityagent",
        93: "_calendar", 94: "_teamsserver", 95: "_update_sharing", 96: "_installer",
        97: "_atsserver", 98: "_lpadmin", 99: "_unknown", 241: "_distnote",
        501: "mobile"
    ]

    static func userName(_ uid: uid_t) -> String {
        lookupLock.lock()
        defer { lookupLock.unlock() }
        if let cached = userCache[uid] { return cached }

        let numericID = Int32(bitPattern: uid)
        let resolved: String
        if let record = getpwuid(uid), let rawName = record.pointee.pw_name {
            let name = String(cString: rawName)
            resolved = name.isEmpty
                ? (readDatabaseName(path: "/etc/passwd", id: numericID, nameColumn: 0, idColumn: 2)
                    ?? fallbackUsers[numericID] ?? String(uid))
                : name
        } else {
            resolved = readDatabaseName(path: "/etc/passwd", id: numericID, nameColumn: 0, idColumn: 2)
                ?? fallbackUsers[numericID]
                ?? String(uid)
        }
        userCache[uid] = resolved
        return resolved
    }

    static func groupName(_ gid: gid_t) -> String {
        lookupLock.lock()
        defer { lookupLock.unlock() }
        if let cached = groupCache[gid] { return cached }

        let numericID = Int32(bitPattern: gid)
        let resolved: String
        if let record = getgrgid(gid), let rawName = record.pointee.gr_name {
            let name = String(cString: rawName)
            resolved = name.isEmpty
                ? (readDatabaseName(path: "/etc/group", id: numericID, nameColumn: 0, idColumn: 2)
                    ?? fallbackGroups[numericID] ?? String(gid))
                : name
        } else {
            resolved = readDatabaseName(path: "/etc/group", id: numericID, nameColumn: 0, idColumn: 2)
                ?? fallbackGroups[numericID]
                ?? String(gid)
        }
        groupCache[gid] = resolved
        return resolved
    }

    private static func readDatabaseName(path: String, id: Int32, nameColumn: Int, idColumn: Int) -> String? {
        guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        for line in contents.split(whereSeparator: \.isNewline) {
            let columns = line.split(separator: ":", omittingEmptySubsequences: false)
            guard columns.count > max(nameColumn, idColumn),
                  Int32(columns[idColumn]) == id else { continue }
            let name = String(columns[nameColumn])
            if !name.isEmpty && !name.hasPrefix("+") { return name }
        }
        return nil
    }
}
