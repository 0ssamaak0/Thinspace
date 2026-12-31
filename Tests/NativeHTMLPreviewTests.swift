import Network
import WebKit
import XCTest
@testable import Thinspace

@MainActor
final class NativeHTMLPreviewTests: XCTestCase {
    private func ready(_ preview: NativeHTMLPreview) async throws -> WKWebView {
        let deadline = ContinuousClock.now + .seconds(10)
        while preview.state == .loading, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(preview.state, .ready)
        return try XCTUnwrap(preview.webView)
    }

    // Test-only instrumentation in the wrapper. The app itself installs no
    // message handler. A message crosses the opaque boundary only in this test.
    private func report(_ view: WKWebView) async throws -> [String: Any] {
        _ = try await view.evaluateJavaScript("""
        window.sample = null;
        window.onmessage = event => {
            if (event.source === frames[0]) window.sample = { ...event.data, origin: event.origin };
        };
        frames[0].postMessage("sample", "*"); true
        """)
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if let result = try await view.evaluateJavaScript("window.sample") as? [String: Any] {
                return result
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw PreviewTestError.noFrameResponse
    }

    private enum PreviewTestError: Error { case noFrameResponse }

    func testRunsInlineDemoInsideOpaqueFrameAndShowsEmbeddedImage() async throws {
        let preview = NativeHTMLPreview()
        defer { preview.close() }
        XCTAssertEqual(preview.state, .idle)
        XCTAssertNil(preview.webView)
        preview.load("""
        <!doctype html><html><head><style>button{color:rgb(8,124,100)}</style></head>
        <body><button id="step">Increment</button>
        <textarea>"></iframe><script>window.escaped = true</script> &amp; 🟢</textarea>
        <img id="dot" src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==">
        <script>
        const button = document.getElementById("step");
        let count = 0;
        button.onclick = () => ++count;
        onmessage = () => {
            button.click();
            let isolated = false, storageBlocked = false;
            try { parent.document.body.id = 'changed'; } catch { isolated = true; }
            try { localStorage.setItem("sample", "1"); } catch { storageBlocked = true; }
            parent.postMessage({ count, isolated, storageBlocked,
                color: getComputedStyle(button).color,
                imageWidth: document.getElementById("dot").naturalWidth,
                text: document.querySelector("textarea").value }, "*");
        };
        </script></body></html>
        """)
        let view = try await ready(preview)
        XCTAssertFalse(view.configuration.websiteDataStore.isPersistent)
        XCTAssertFalse(view.configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        XCTAssertEqual(view.configuration.defaultWebpagePreferences.securityRestrictionMode, .lockdown)
        let first = try await report(view)
        XCTAssertEqual(first["origin"] as? String, "null")
        XCTAssertEqual(first["isolated"] as? Bool, true)
        XCTAssertEqual(first["storageBlocked"] as? Bool, true)
        XCTAssertEqual(first["count"] as? Int, 1)
        XCTAssertEqual(first["color"] as? String, "rgb(8, 124, 100)")
        XCTAssertEqual(first["imageWidth"] as? Int, 1)
        XCTAssertTrue((first["text"] as? String)?.contains("& 🟢") == true)
        let second = try await report(view)
        XCTAssertEqual(second["count"] as? Int, 2)
        let intact = try await view.evaluateJavaScript("!window.escaped && !document.body.id && frames.length === 1")
        XCTAssertEqual(intact as? Bool, true)
    }

    func testBlocksConnectionsFileReadsNestedLoadsAndNavigation() async throws {
        // A loopback-only canary catches actual connections even when the demo
        // would be unable to inspect a response because of same-origin policy.
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        defer { listener.cancel() }
        let started = expectation(description: "Loopback is listening")
        let contacted = expectation(description: "No request leaves the preview")
        contacted.isInverted = true
        listener.stateUpdateHandler = { if case .ready = $0 { started.fulfill() } }
        listener.newConnectionHandler = { connection in
            connection.cancel()
            contacted.fulfill()
        }
        listener.start(queue: .main)
        await fulfillment(of: [started], timeout: 3)
        let host = "127.0.0.1:\(try XCTUnwrap(listener.port).rawValue)"
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("Synthetic local file".utf8).write(to: temp)
        defer { try? FileManager.default.removeItem(at: temp) }
        let preview = NativeHTMLPreview()
        defer { preview.close() }
        preview.load("""
        <script>
        const blocked = {};
        addEventListener("securitypolicyviolation", e => blocked[e.effectiveDirective] = true);
        const request = async url => {
            try { await fetch(url, {mode:"no-cors"}); return false; } catch { return true; }
        };
        const files = request("\(temp.absoluteString)");
        const remote = request("http://\(host)/fetch");
        try { new WebSocket("ws://\(host)/socket"); } catch {}
        try { navigator.sendBeacon("http://\(host)/beacon", "sample"); } catch {}
        const popup = window.open("about:blank") == null;
        const dialogs = !confirm("ignored") && prompt("ignored") === null;
        try { top.location = "http://\(host)/top"; } catch {}
        onmessage = async () => {
            location.href = "http://\(host)/jump";
            parent.postMessage({popup, dialogs, file: await files, remote: await remote,
                rtc: typeof RTCPeerConnection, blocked}, "*");
        };
        </script>
        <style>body{background-image:url("http://\(host)/css")}</style>
        <link rel="preconnect" href="http://\(host)">
        <link rel="preload" href="http://\(host)/preload" as="image">
        <img src="http://\(host)/pixel">
        <script src="http://\(host)/script"></script>
        <iframe src="http://\(host)/nested"></iframe>
        <iframe srcdoc="&lt;img src='http://\(host)/deeper'&gt;"></iframe>
        <a download href="http://\(host)/download">Download</a>
        <script>document.querySelector('a').click()</script>
        <form action="http://\(host)/form"><input name="name" value="sample"></form>
        <script>document.forms[0].submit()</script>
        """)
        let view = try await ready(preview)
        let result = try await report(view)
        XCTAssertEqual(result["origin"] as? String, "null")
        for key in ["file", "remote", "popup", "dialogs"] {
            XCTAssertEqual(result[key] as? Bool, true, key)
        }
        XCTAssertEqual(result["rtc"] as? String, "undefined")
        XCTAssertEqual((result["blocked"] as? [String: Bool])?["connect-src"], true)
        await fulfillment(of: [contacted], timeout: 0.4)
        XCTAssertEqual(view.url?.absoluteString, "about:blank")
        XCTAssertEqual(preview.state, .ready)
        // A denied location change must also leave the original child usable.
        _ = try await report(view)
    }

    func testCloseRetryAndTerminationInvalidatePreviousLoads() async throws {
        let preview = NativeHTMLPreview()
        defer { preview.close() }
        preview.load(String(repeating: "x", count: NativeHTMLPreview.maximumBytes + 1))
        guard case .failed = preview.state else { return XCTFail("Oversized source ran") }
        XCTAssertNil(preview.webView)
        preview.load("Cancelled")
        preview.close()
        await Task.yield()
        XCTAssertNil(preview.webView)
        XCTAssertEqual(preview.state, .idle)
        preview.load("<p>First</p>")
        let first = try await ready(preview)
        preview.webViewWebContentProcessDidTerminate(first)
        guard case .failed = preview.state else { return XCTFail("Missing termination error") }
        XCTAssertNil(preview.webView)
        XCTAssertNil(first.uiDelegate)
        XCTAssertNil(first.navigationDelegate)
        preview.load("<p>Retry</p>")
        let retry = try await ready(preview)
        XCTAssertFalse(first.configuration.websiteDataStore === retry.configuration.websiteDataStore)
        preview.webViewWebContentProcessDidTerminate(first)
        XCTAssertEqual(preview.state, .ready)
        XCTAssertTrue(preview.webView === retry)
        preview.close()
        // Model a host that retains the WKWebView during a transition. The
        // previous document must still be discarded, including its scripts.
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if let count = try? await retry.evaluateJavaScript("frames.length") as? Int, count == 0 { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("The closed view retained its demo frame.")
    }
}
