import Foundation

/// 专辑夹：把多张专辑在主界面合并成一个条目（可拖动合并）。
///
/// 注意：`AlbumGroup.id` 每次扫描都会重新生成（`UUID()`），所以成员不能用 id 记录，
/// 必须用稳定键 —— 专辑目录路径优先，否则「专辑名|艺术家」。
struct AlbumFolder: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var albumKeys: [String]
}

/// 主界面网格里的一格：普通专辑 / 专辑夹
enum AlbumEntry: Identifiable {
    case album(AlbumGroup)
    case folder(AlbumFolder, [AlbumGroup])

    var id: String {
        switch self {
        case .album(let a): return "a:" + a.id.uuidString
        case .folder(let f, _): return "f:" + f.id.uuidString
        }
    }
}

extension AudioLibrary {
    /// 专辑的稳定标识：目录路径 + 专辑名。
    /// 只用路径会撞键 —— CUE 分轨的多张 CD、或同一目录下的多张专辑
    /// folderURL 完全相同，导致「拖动合并」被当成自己拖自己而直接忽略。
    static func albumKey(_ album: AlbumGroup) -> String {
        if let path = album.folderURL?.path, !path.isEmpty {
            return path + "|" + album.name
        }
        return "\(album.name)|\(album.artist)"
    }

    /// 网格数据源：先是专辑夹（按记录顺序），再是未分组的专辑（按名称）
    var displayEntries: [AlbumEntry] {
        let keyed = Dictionary(albums.map { (Self.albumKey($0), $0) }, uniquingKeysWith: { first, _ in first })
        var used = Set<String>()
        var entries: [AlbumEntry] = []

        for folder in albumFolders {
            let members = folder.albumKeys
                .compactMap { keyed[$0] }
                .filter { !used.contains(Self.albumKey($0)) }
                .sorted { $0.name < $1.name }
            guard !members.isEmpty else { continue }
            for m in members { used.insert(Self.albumKey(m)) }
            entries.append(.folder(folder, members))
        }

        for album in albums.sorted(by: { $0.name < $1.name }) where !used.contains(Self.albumKey(album)) {
            entries.append(.album(album))
        }
        return entries
    }

    // MARK: - 合并 / 移出 / 解散

    /// 把 source 专辑并入 target 所在的专辑夹（target 若不在任何夹里，则新建一个夹）
    func mergeAlbum(_ source: AlbumGroup, into target: AlbumGroup) {
        let sKey = Self.albumKey(source)
        let tKey = Self.albumKey(target)
        guard sKey != tKey else { return }

        // 先从它原来的夹里移出
        for i in albumFolders.indices {
            albumFolders[i].albumKeys.removeAll { $0 == sKey }
        }
        if let idx = albumFolders.firstIndex(where: { $0.albumKeys.contains(tKey) }) {
            if !albumFolders[idx].albumKeys.contains(sKey) {
                albumFolders[idx].albumKeys.append(sKey)
            }
        } else {
            albumFolders.insert(AlbumFolder(name: target.name, albumKeys: [tKey, sKey]), at: 0)
        }
        albumFolders = albumFolders.filter { !$0.albumKeys.isEmpty }
        saveAlbumFolders()
        objectWillChange.send()
    }

    /// 把专辑拖进已有的专辑夹
    func addAlbum(_ album: AlbumGroup, toFolder folderID: UUID) {
        let key = Self.albumKey(album)
        for i in albumFolders.indices {
            albumFolders[i].albumKeys.removeAll { $0 == key }
        }
        guard let idx = albumFolders.firstIndex(where: { $0.id == folderID }) else {
            saveAlbumFolders(); return
        }
        if !albumFolders[idx].albumKeys.contains(key) {
            albumFolders[idx].albumKeys.append(key)
        }
        albumFolders = albumFolders.filter { !$0.albumKeys.isEmpty }
        saveAlbumFolders()
        objectWillChange.send()
    }

    /// 把专辑移出所属专辑夹（夹空了就删除）
    func removeAlbumFromFolders(_ album: AlbumGroup) {
        let key = Self.albumKey(album)
        for i in albumFolders.indices {
            albumFolders[i].albumKeys.removeAll { $0 == key }
        }
        albumFolders = albumFolders.filter { !$0.albumKeys.isEmpty }
        saveAlbumFolders()
        objectWillChange.send()
    }

    func dissolveFolder(_ folderID: UUID) {
        albumFolders.removeAll { $0.id == folderID }
        saveAlbumFolders()
        objectWillChange.send()
    }

    func renameFolder(_ folderID: UUID, to name: String) {
        guard let idx = albumFolders.firstIndex(where: { $0.id == folderID }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        albumFolders[idx].name = trimmed
        saveAlbumFolders()
    }

    /// 扫描结束后调用：丢掉已不存在的专辑键，空夹自动消失
    func pruneAlbumFolders() {
        let valid = Set(albums.map { Self.albumKey($0) })
        var changed = false
        var kept: [AlbumFolder] = []
        for folder in albumFolders {
            let keys = folder.albumKeys.filter { valid.contains($0) }
            if keys.count != folder.albumKeys.count { changed = true }
            guard !keys.isEmpty else { changed = true; continue }
            var f = folder
            f.albumKeys = keys
            kept.append(f)
        }
        if changed {
            albumFolders = kept
            saveAlbumFolders()
        }
    }

    // MARK: - 持久化

    func loadAlbumFolders() {
        guard let data = UserDefaults.standard.data(forKey: Self.albumFoldersKey),
              let decoded = try? JSONDecoder().decode([AlbumFolder].self, from: data) else { return }
        albumFolders = decoded
    }

    func saveAlbumFolders() {
        guard let data = try? JSONEncoder().encode(albumFolders) else { return }
        UserDefaults.standard.set(data, forKey: Self.albumFoldersKey)
    }

    static let albumFoldersKey = "albumFoldersV1"
}
