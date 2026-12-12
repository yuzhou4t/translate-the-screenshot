// Separate WebView2 profile and an origin-checked, usage-only bridge. No cookie export.
using System;
using System.Drawing;
using System.IO;
using System.Text;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

sealed class Dashboard : Form {
    readonly WebView2 view = new WebView2();
    readonly Button read = new Button();
    readonly Label address = new Label();
    readonly bool interactive;
    readonly bool bot;
    readonly bool history;
    readonly Timer timeout = new Timer();
    bool requested;
    int result = 1;

    [STAThread]
    static int Main(string[] args) {
        if (args.Length == 1 && args[0] == "verify") {
            using (var script = typeof(Dashboard).Assembly.GetManifestResourceStream("TTS.History.js"))
                if (script == null || script.Length == 0) return 5;
            try {
                return String.IsNullOrEmpty(CoreWebView2Environment.GetAvailableBrowserVersionString()) ? 4 : 0;
            } catch (WebView2RuntimeNotFoundException) { return 4; }
        }
        if (args.Length != 2 || (args[0] != "cursor" && args[0] != "grokBot") ||
            (args[1] != "connect" && args[1] != "refresh" && args[1] != "disconnect" &&
             !(args[0] == "cursor" && args[1] == "history"))) return 2;
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        using (var form = new Dashboard(args[0], args[1])) {
            Application.Run(form);
            return form.result;
        }
    }

    static bool Trusted(string url) {
        Uri u;
        return Uri.TryCreate(url, UriKind.Absolute, out u) && u.Scheme == "https" &&
            u.Host == "cursor.com" && u.IsDefaultPort &&
            (u.AbsolutePath == "/dashboard" || u.AbsolutePath.StartsWith("/dashboard/", StringComparison.Ordinal));
    }

    Dashboard(string service, string mode) {
        interactive = mode == "connect";
        bot = service == "grokBot";
        history = mode == "history";
        Text = "TTS · " + (bot ? "Grok Bot" : "Cursor") + " 账号";
        ClientSize = new Size(980, 690);
        StartPosition = FormStartPosition.CenterScreen;
        if (!interactive) { Opacity = 0; ShowInTaskbar = false; }
        var bar = new Panel { Dock = DockStyle.Top, Height = 46 };
        read.Text = "已登录，读取额度";
        read.Width = 170;
        read.Dock = DockStyle.Right;
        read.Enabled = false;
        read.Click += delegate { Query(); };
        address.Dock = DockStyle.Fill;
        address.TextAlign = ContentAlignment.MiddleLeft;
        address.Text = "正在载入 Cursor 官方用量页…";
        bar.Controls.Add(address);
        bar.Controls.Add(read);
        view.Dock = DockStyle.Fill;
        Controls.Add(view);
        Controls.Add(bar);
        timeout.Interval = interactive ? 580000 : history ? 85000 : 30000;
        timeout.Tick += delegate { Close(); };
        Shown += async delegate {
            timeout.Start();
            try {
                var profile = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                                           "TTS", "Dashboard", service);
                var env = await CoreWebView2Environment.CreateAsync(null, profile);
                await view.EnsureCoreWebView2Async(env);
                var core = view.CoreWebView2;
                if (mode == "disconnect") {
                    await core.Profile.ClearBrowsingDataAsync();
                    result = 0;
                    Close();
                    return;
                }
                core.Settings.AreHostObjectsAllowed = false;
                core.Settings.AreDevToolsEnabled = false;
                core.Settings.IsPasswordAutosaveEnabled = false;
                core.Settings.IsGeneralAutofillEnabled = false;
                core.PermissionRequested += (s, e) => { e.State = CoreWebView2PermissionState.Deny; };
                core.DownloadStarting += (s, e) => { e.Cancel = true; };
                core.NewWindowRequested += (s, e) => {
                    e.Handled = true;
                    if (interactive && e.Uri.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
                        core.Navigate(e.Uri);
                };
                core.NavigationStarting += (s, e) => {
                    read.Enabled = false;
                    requested = false;
                    if (!e.Uri.StartsWith("https://", StringComparison.OrdinalIgnoreCase)) e.Cancel = true;
                    if (!interactive && !Trusted(e.Uri)) { e.Cancel = true; BeginInvoke(new Action(Close)); }
                };
                core.SourceChanged += (s, e) => {
                    Uri loc;
                    if (Uri.TryCreate(core.Source, UriKind.Absolute, out loc))
                        address.Text = "   " + loc.GetLeftPart(UriPartial.Authority) + "   ·   请核对网站后再登录";
                    read.Enabled = Trusted(core.Source);
                };
                core.NavigationCompleted += (s, e) => {
                    if (e.IsSuccess && Trusted(core.Source)) {
                        read.Enabled = true;
                        if (!interactive) Query();
                    } else if (!interactive) Close();
                };
                core.WebMessageReceived += (s, e) => {
                    if (!requested || !Trusted(e.Source) || !Trusted(core.Source)) return;
                    string payload;
                    try { payload = e.TryGetWebMessageAsString(); } catch { return; }
                    var prefix = history ? "tts-history:" : "tts-quota:";
                    if (!payload.StartsWith(prefix, StringComparison.Ordinal)) return;
                    requested = false;
                    payload = payload.Substring(prefix.Length);
                    if (payload == "" || payload.Length > (history ? 32 * 1024 * 1024 + 25 : 256000)) {
                        if (!interactive) { Close(); return; }
                        address.Text = "   未取得个人额度，请检查账号或关闭此窗口。";
                        read.Enabled = true;
                        return;
                    }
                    var bytes = Encoding.UTF8.GetBytes(payload);
                    var stream = Console.OpenStandardOutput();
                    stream.Write(bytes, 0, bytes.Length);
                    stream.Flush();
                    result = 0;
                    Close();
                };
                core.Navigate("https://cursor.com/dashboard/usage");
            } catch {
                if (interactive) MessageBox.Show("无法启动账号页，请检查 Microsoft Edge WebView2 Runtime。", "TTS");
                Close();
            }
        };
    }

    async void Query() {
        if (requested || !Trusted(view.CoreWebView2.Source)) return;
        requested = true;
        read.Enabled = false;
        if (history) {
            try {
                using (var stream = typeof(Dashboard).Assembly.GetManifestResourceStream("TTS.History.js"))
                using (var reader = new StreamReader(stream, Encoding.UTF8))
                    await view.CoreWebView2.ExecuteScriptAsync(reader.ReadToEnd());
            } catch { Close(); }
            return;
        }
        // Only numbers, reset dates and flags leave the current dashboard origin in quota mode.
        const string script = @"(async function(bot) {
            if (location.origin !== 'https://cursor.com' || !location.pathname.startsWith('/dashboard')) return;
            const paths = bot ? ['/api/dashboard/get-sand-usage-status'] :
                                ['/api/dashboard/get-current-period-usage','/api/usage-summary'];
            const allowed = new Set(['planUsage','plan','individualUsage','spendLimitUsage','onDemand',
                'autoPercentUsed','apiPercentUsed','totalPercentUsed','limit','includedSpend','used',
                'individualLimit','individualUsed','billingCycleEnd','billingCycleEndDate','usagePercent',
                'hasNonZeroIncludedLimit','usesPooledEnterpriseAllowance','nextResetTimestampUtc','enabled','seconds']);
            for (const path of paths) {
                try {
                    const options = path === '/api/usage-summary' ? {} :
                        {method:'POST',headers:{'Content-Type':'application/json'},body:'{}'};
                    const r = await fetch(path,{...options,credentials:'same-origin',redirect:'error',cache:'no-store'});
                    if (!r.ok) continue;
                    const data = await r.json();
                    const safe = JSON.stringify(data,(k,v)=> !k || allowed.has(k) ? v : undefined);
                    if (safe && safe !== '{}') { chrome.webview.postMessage('tts-quota:'+safe); return; }
                } catch {}
            }
            chrome.webview.postMessage('tts-quota:');
        })";
        try { await view.CoreWebView2.ExecuteScriptAsync(script + (bot ? "(true)" : "(false)")); }
        catch { Close(); }
    }
}
