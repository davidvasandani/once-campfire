import SafariServices

/// Clears the web session held by the app's Safari view. The app never reads
/// that session; clearing all of it is the only operation it performs.
@MainActor
protocol WebsiteDataClearing {
    func clearWebsiteData() async
}

/// Production clearer: `SFSafariViewController.DataStore.default`
/// (SafariServices, `API_AVAILABLE(ios(16.0))`).
///
/// What the SDK promises (`SFSafariViewControllerDataStore.h`, iOS 26.5 SDK):
/// it clears "all local storage, cached resources, and cookies" accrued from
/// browsing inside this app's Safari views. It is app-wide, not per site, and
/// the completion handler reports no success or failure. It does not touch the
/// Safari app's own data, so a session the member opened with "Open in Safari"
/// is not cleared.
struct SafariWebsiteDataClearer: WebsiteDataClearing {
    func clearWebsiteData() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            SFSafariViewController.DataStore.default.clearWebsiteData {
                continuation.resume()
            }
        }
    }
}
