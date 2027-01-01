"""Offline Chromium QA for the allowlisted synthetic audience fixture.

Requires Python Playwright and an installed Chromium; no install commands,
registry access, external link navigation, or network access are permitted.
Use only the extracted public-audience-fixture-test-only CI artifact.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re

from playwright.sync_api import sync_playwright


HTML = "site/packages/fixture-app/index.html"
CATALOG = "catalog/v1/catalog.json"
DETAIL = "catalog/v1/packages/fixture-app.json"
FILES = {HTML, CATALOG, DETAIL, "TEST-FIXTURE-ONLY.txt", "fixture-receipt.json"}


def require(condition, message):
    if not condition:
        raise AssertionError(message)


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def read_fixture(root, expected_head, expected_run):
    actual = {p.relative_to(root).as_posix() for p in root.rglob("*") if p.is_file()}
    require(actual == FILES, "unexpected artifact members")
    require("Never install, publish" in (root / "TEST-FIXTURE-ONLY.txt").read_text(),
            "missing test-only boundary")
    receipt = json.loads((root / "fixture-receipt.json").read_text())
    require(receipt["schemaVersion"] == 1 and
            receipt["scope"] == "synthetic-audience-fixture-test-only", "receipt scope")
    require(re.fullmatch(r"[a-f0-9]{40}", receipt["checkoutSha"]), "invalid checkout SHA")
    require(receipt["headSha"] == expected_head and str(receipt["runId"]) == expected_run,
            "receipt does not bind expected public run/head")
    require(receipt["files"] == {p: sha(root / p) for p in sorted(FILES - {
        "TEST-FIXTURE-ONLY.txt", "fixture-receipt.json"})}, "artifact bytes differ")
    catalog = json.loads((root / CATALOG).read_text())
    model = json.loads((root / DETAIL).read_text())["package"]
    require(catalog["schemaVersion"] == catalog["interfaceSchemaVersion"] == 1,
            "catalog contract versions")
    require(len(catalog["packages"]) == 1, "fixture only")
    entry = catalog["packages"][0]
    require(entry["slug"] == model["slug"] == "fixture-app" and
            entry["id"] == model["identity"]["id"] == "Example.FixtureApp" and
            model["release"]["repository"] == "example/project" and
            model["artifacts"]["installer"]["sha256"] == "a"*64 and
            model["artifacts"]["portable"]["sha256"] == "b"*64 and
            model["identity"]["description"].startswith("SYNTHETIC TEST ONLY:"),
            "not the declared synthetic fixture")
    require(entry["name"] == model["identity"]["name"] and
            entry["version"] == model["release"]["version"] and
            entry["state"] == model["state"] and
            entry["detail"] == "packages/fixture-app.json", "detail/catalog drift")
    require([i["client"] for i in entry["interfaces"]] ==
            ["scoop", "winget", "chocolatey"], "client set drift")
    return receipt, entry, model


def focus_by_tab(page, target):
    for _ in range(20):
        if target.evaluate("(el) => document.activeElement === el"):
            return
        page.keyboard.press("Tab")
    raise AssertionError("target unreachable by Tab: " + target.inner_text())


def no_overflow(page):
    require(page.evaluate("""() => {
        let w = document.documentElement.clientWidth;
        if (document.documentElement.scrollWidth > w) return false;
        return [...document.querySelectorAll('pre, nav a, details[open] dd')]
          .every(e => {const r = e.getBoundingClientRect();
            return r.left >= 0 && r.right <= w && e.scrollWidth <= e.clientWidth;});
    }"""), "horizontal overflow")


def verify_viewport(browser, root, entry, model, width):
    context = browser.new_context(viewport={"width": width, "height": 900},
                                  offline=True, service_workers="block")
    page = context.new_page()
    unexpected = []
    errors = []
    context.route("http://**/*", lambda route: route.abort())
    context.route("https://**/*", lambda route: route.abort())
    page.on("request", lambda request: unexpected.append(request.url)
            if not request.url.startswith("file:") else None)
    page.on("pageerror", lambda error: errors.append(str(error)))
    try:
        page.goto((root / HTML).resolve().as_uri())
        require(page.get_by_role("heading", level=1).inner_text() ==
                f"{entry['name']} {entry['version']}", "visible identity mismatch")
        require(model["identity"]["description"] in page.locator("main").inner_text(),
                "visible fixture warning missing")
        skip = page.get_by_role("link", name="Skip to package")
        require(skip.bounding_box()["y"] < 0, "skip should be initially offscreen")
        page.keyboard.press("Tab")
        require(skip.evaluate("(el) => document.activeElement === el"), "skip link first")
        require(skip.bounding_box()["y"] >= 0, "keyboard skip link not visible")
        require(skip.evaluate("(el) => getComputedStyle(el).outlineStyle !== 'none'"),
                "missing skip focus indicator")
        page.keyboard.press("Enter")
        require(page.evaluate("location.hash") == "#main", "skip activation failed")
        install = page.get_by_role("navigation").get_by_role("link", name="Install")
        page.keyboard.press("Tab")
        require(install.evaluate("(el) => document.activeElement === el"),
                "skip did not advance focus into main navigation")
        page.keyboard.press("Enter")
        require(page.evaluate("location.hash") == "#install", "install link activation")
        no_overflow(page)
        for interface in entry["interfaces"]:
            section = page.locator('section[aria-labelledby="client-' + interface["client"] + '"]')
            require(section.get_by_role("heading").inner_text() == interface["label"],
                    "client label drift")
            require(section.locator("p").all_inner_texts() ==
                    [interface["prerequisite"], interface["limitation"]], "client facts drift")
            require(section.locator("pre code").inner_text() == interface["installCommand"],
                    "client command drift")
            client = interface["client"]
            expected_mode = {"scoop": "git-bucket", "winget": "local-manifest",
                             "chocolatey": "local-folder"}[client]
            expected_artifact = {"scoop": "portable", "winget": model["clients"]["winget"]["artifact"],
                                 "chocolatey": "installer"}[client]
            require(interface["mode"] == expected_mode and
                    interface["artifact"] == expected_artifact, "client mode/artifact drift")
        # Reload to test nav links from the beginning with actual keyboard input.
        page.goto((root / HTML).resolve().as_uri())
        trust = page.get_by_role("navigation").get_by_role("link", name="Trust and evidence")
        focus_by_tab(page, trust)
        page.keyboard.press("Enter")
        require(page.evaluate("location.hash") == "#trust", "trust link activation")
        release = page.get_by_role("link", name="Immutable product release")
        require(release.get_attribute("href") == model["release"]["releaseUrl"], "release URL drift")
        focus_by_tab(page, release)  # Focus only: never navigate external fixture URL.
        details = page.locator("#trust details")
        summary = details.locator("summary")
        require(not details.evaluate("(el) => el.open") and not details.locator("dl").is_visible(),
                "trust details should be collapsed")
        focus_by_tab(page, summary)
        page.keyboard.press("Space")
        require(details.evaluate("(el) => el.open") and details.locator("dl").is_visible(),
                "keyboard expansion of trust details failed")
        values = details.locator("dd").all_inner_texts()
        require(values == [model["state"][k] for k in ("provenance", "lifecycle", "promotion")] +
                [model["release"]["sourceSha"], model["artifacts"]["installer"]["sha256"],
                 model["artifacts"]["portable"]["sha256"]], "visible trust evidence drift")
        no_overflow(page)
        page.keyboard.press("Space")
        require(not details.evaluate("(el) => el.open") and not details.locator("dl").is_visible(),
                "keyboard trust collapse failed")
        page.goto((root / HTML).resolve().as_uri())
        agents = page.get_by_role("navigation").get_by_role("link", name="Automation and agents")
        focus_by_tab(page, agents)
        page.keyboard.press("Enter")
        require(page.evaluate("location.hash") == "#structured", "automation link activation")
        machine = page.locator("#structured details")
        require(not machine.locator("p").is_visible(), "machine details initially collapsed")
        focus_by_tab(page, machine.locator("summary"))
        page.keyboard.press("Enter")
        require(machine.evaluate("(el) => el.open") and machine.locator("p").is_visible(),
                "machine details keyboard expansion failed")
        require("Catalog schema version 1; interface schema version 1" in
                machine.locator("p").inner_text(), "machine contract mismatch")
        require(CATALOG in page.locator("#structured").inner_text(), "catalog pointer missing")
        no_overflow(page)
        page.keyboard.press("Enter")
        require(not machine.locator("p").is_visible(), "machine details keyboard collapse failed")
        require(not unexpected and not errors, "unexpected network requests or page errors")
        return {"width": width, "keyboardSkip": "PASS", "navigation": "PASS",
                "details": "PASS", "horizontalLayout": "PASS",
                "clientFacts": "PASS", "trustFacts": "PASS", "networkRequests": 0}
    finally:
        context.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixture_root", type=Path)
    parser.add_argument("--head", required=True)
    parser.add_argument("--run-id", required=True)
    parser.add_argument("--chromium-executable")
    args = parser.parse_args()
    receipt, entry, model = read_fixture(args.fixture_root, args.head, args.run_id)
    with sync_playwright() as playwright:
        options = {"headless": True}
        if args.chromium_executable:
            options["executable_path"] = args.chromium_executable
        browser = playwright.chromium.launch(**options)
        try:
            checks = [verify_viewport(browser, args.fixture_root, entry, model, width)
                      for width in (320, 1280)]
            print(json.dumps({"scope": receipt["scope"], "headSha": receipt["headSha"],
                              "checkoutSha": receipt["checkoutSha"], "runId": receipt["runId"],
                              "files": receipt["files"], "chromium": browser.version,
                              "viewports": checks, "outcome": "PASS"}, indent=2))
        finally:
            browser.close()


if __name__ == "__main__":
    main()
