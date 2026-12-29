/// What to do about one page, given what each side holds. Contents are compared
/// by MD5, which is what Google reports for a file.
enum SyncStep: Equatable {
    /// Both sides hold the same bytes.
    case settle
    case upload
    case download
    /// Each side has words the other has not seen.
    case keepBoth
    /// Make the file in Drive: the first try never arrived, or it was removed
    /// there and has been written in since.
    case create
    /// Removed from Drive, or no longer within reach, and unchanged here. The
    /// phone's copy stays.
    case leave
    /// Neither side has it any more.
    case forget

    /// `agreed` is what both sides held after the last sync, nil if there has
    /// not been one. `local` and `remote` are nil when that side has no file.
    static func next(agreed: String?, local: String?, remote: String?) -> SyncStep {
        switch (local, remote) {
        case (nil, nil): .forget
        // Removing a page is never guessed at from a missing file.
        case (nil, _?): .download
        case (let local?, nil): local == agreed ? .leave : .create
        case (let local?, let remote?):
            if local == remote { .settle }
            else if local == agreed { .download }
            else if remote == agreed { .upload }
            else { .keepBoth }
        }
    }
}
