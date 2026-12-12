// Run only inside the previously connected Cursor dashboard. Keep credentials in WebView2.
(async () => {
    "use strict";
    const onDashboard = () => location.origin === "https://cursor.com" && /^\/dashboard(?:\/|$)/.test(location.pathname);
    const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
    const post = text => { if (onDashboard()) chrome.webview.postMessage("tts-history:" + text); };
    if (!onDashboard()) return;
    try {
        const account = async () => {
            for (let attempt = 0; attempt < 50; attempt++) {
                if (!onDashboard()) throw Error("origin");
                const menu = document.querySelector('[role="menu"]');
                const addresses = new Set((menu?.textContent?.match(/[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/ig) || [])
                    .map(v => v.trim().toLowerCase()));
                if (addresses.size === 1) {
                    const bytes = new TextEncoder().encode([...addresses][0]);
                    const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
                    return Array.from(hash.slice(0, 12), n => n.toString(16).padStart(2, "0")).join("");
                }
                if (addresses.size > 1) throw Error("ambiguous account");
                if (!menu && attempt % 5 === 0) {
                    const button = document.querySelector('button[aria-label="User menu"],[role="button"][aria-label="User menu"]');
                    if (button && attempt % 10 === 0) button.click();
                    else if (button) button.dispatchEvent(new PointerEvent("pointerdown", {button: 0, bubbles: true}));
                }
                await delay(250);
            }
            throw Error("account");
        };
        const id = await account();
        const endpoint = "/api/dashboard/export-usage-events-csv?startDate=1577836800000&endDate=" + Date.now() + "&strategy=tokens";
        const response = await fetch(endpoint, {credentials: "same-origin", redirect: "error", cache: "no-store"});
        if (!response.ok || !/csv/i.test(response.headers.get("content-type") || "")) throw Error("export");
        const maxSize = 32 * 1024 * 1024;
        if (Number(response.headers.get("content-length")) > maxSize) throw Error("large");
        const csv = await response.text();
        if (!csv || csv.length > maxSize || await account() !== id) throw Error("invalid");
        post(id + "\n" + csv);
    } catch {
        post("");
    }
})();
