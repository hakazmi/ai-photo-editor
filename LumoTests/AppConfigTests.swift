import XCTest
@testable import Lumo

/// Supabase config from Info.plist (scripts/gen-config.sh). Never prints the values.
final class AppConfigTests: XCTestCase {
    func testSupabaseURLIsHTTPSSupabaseHost() throws {
        try XCTSkipIf(AppConfig.supabaseURL.isEmpty, "No Supabase config (.env file missing): mock services")
        let url = try XCTUnwrap(URL(string: AppConfig.supabaseURL), "supabaseURL is not a URL")
        XCTAssertEqual(url.scheme, "https", "supabaseURL must use https")
        XCTAssertTrue(url.host?.hasSuffix(".supabase.co") == true, "supabaseURL host must end in .supabase.co")
        XCTAssertFalse(AppConfig.supabaseAnonKey.isEmpty, "anon key must be set with the URL")
    }
}
