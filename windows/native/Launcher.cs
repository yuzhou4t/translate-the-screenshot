// No installer, global environment changes or external Python needed.
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows.Forms;

[assembly: AssemblyTitle("TTS")]
[assembly: AssemblyProduct("Translate the Screenshot")]
[assembly: AssemblyVersion("0.3.0.1")]
[assembly: AssemblyFileVersion("0.3.0.1")]

internal static class Launcher {
    [STAThread]
    static int Main(string[] arguments) {
        bool normal = arguments.Length == 0;
        string mode = String.Join(" ", arguments);
        if (!normal && mode != "--verify-installation" && mode != "--export-usage" &&
            mode != "--export-usage --due") return 2;
        try {
            string home = AppDomain.CurrentDomain.BaseDirectory;
            string python = Path.Combine(home, "runtime", "pythonw.exe");
            string entry = Path.Combine(home, "windows", "TTS.py");
            if (!File.Exists(python) || !File.Exists(entry)) throw new FileNotFoundException();
            var start = new ProcessStartInfo(python);
            start.Arguments = "-I -B -X utf8 \"" + entry + "\" " + mode;
            start.WorkingDirectory = home;
            start.UseShellExecute = false;
            start.CreateNoWindow = true;
            // Do not inherit a developer Qt installation or plugin search path.
            foreach (string name in new string[] { "QT_PLUGIN_PATH", "QT_QPA_PLATFORM_PLUGIN_PATH",
                     "QT_QPA_PLATFORM", "QML2_IMPORT_PATH", "PYTHONHOME", "PYTHONPATH" })
                start.EnvironmentVariables.Remove(name);
            using (var child = Process.Start(start)) {
                if (!normal) child.WaitForExit();
                else if (!child.WaitForExit(5000)) return 0;
                if (normal && child.ExitCode != 0 && child.ExitCode != 1)
                    throw new InvalidOperationException();
                return child.ExitCode;
            }
        } catch (Exception) {
            if (normal) MessageBox.Show("无法启动 TTS。请完整解压 Windows x64 压缩包，再运行根目录的 TTS.exe。请勿单独移动可执行文件。",
                "TTS", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 3;
        }
    }
}
