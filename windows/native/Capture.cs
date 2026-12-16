// edustudio-capture: records a screen, a window or a region WITHOUT the mouse pointer
// (the editor draws its own, smoother one) and reports where the mouse was and when it
// clicked. Video by ScreenRecorderLib (MIT). Talks in JSON lines on stdout.
//
//   edustudio-capture list
//   edustudio-capture record --out file.mp4 (--at x,y [--region x,y,w,h] | --window hwnd)
//   then write "stop" to stdin.

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using ScreenRecorderLib;

internal static class Program
{
    private const int Fps = 60;

    private static readonly object OutputLock = new object();
    private static readonly Stopwatch Clock = new Stopwatch();
    private static readonly ManualResetEventSlim Started = new ManualResetEventSlim();
    private static readonly ManualResetEventSlim Finished = new ManualResetEventSlim();
    private static volatile bool stopping;
    private static string failure;

    private static IntPtr window = IntPtr.Zero;
    private static Native.RECT area;

    private static int Main(string[] args)
    {
        Native.SetProcessDpiAwarenessContext(new IntPtr(-4)); // physical pixels everywhere
        Console.OutputEncoding = new UTF8Encoding(false);
        try
        {
            if (args.Length == 1 && args[0] == "list") return List();
            if (args.Length > 0 && args[0] == "record") return Record(args);
            Console.Error.WriteLine("usage: list | record --out file (--at x,y [--region x,y,w,h] | --window hwnd)");
            return 2;
        }
        catch (Exception error)
        {
            Emit("{\"type\":\"error\",\"message\":" + Quote(error.Message) + "}");
            Console.Error.WriteLine(error);
            return 1;
        }
    }

    // MARK: window list

    private static int List()
    {
        var items = new List<string>();
        var own = Process.GetCurrentProcess().Id;
        Native.EnumWindows((handle, _) =>
        {
            if (!Native.IsWindowVisible(handle)) return true;
            if ((Native.GetWindowLong(handle, -20) & 0x80) != 0) return true; // tool window
            int cloaked;
            Native.DwmGetWindowAttribute(handle, 14, out cloaked, sizeof(int));
            if (cloaked != 0) return true;
            uint pid;
            Native.GetWindowThreadProcessId(handle, out pid);
            if (pid == own) return true;
            var title = new StringBuilder(256);
            Native.GetWindowText(handle, title, title.Capacity);
            if (title.Length == 0 || title.ToString() == "Program Manager") return true;
            if (!Native.IsIconic(handle))
            {
                var r = Bounds(handle);
                if (r.Width < 120 || r.Height < 90) return true;
            }
            items.Add("{\"id\":\"" + handle.ToInt64() + "\",\"title\":" + Quote(title.ToString()) + "}");
            return true;
        }, IntPtr.Zero);
        Console.WriteLine("{\"windows\":[" + string.Join(",", items) + "]}");
        return 0;
    }

    private static Native.RECT Bounds(IntPtr handle)
    {
        Native.RECT r;
        // The visible frame, without the invisible resize borders.
        if (Native.DwmGetWindowAttribute(handle, 9, out r, Marshal.SizeOf(typeof(Native.RECT))) != 0)
            Native.GetWindowRect(handle, out r);
        return r;
    }

    // MARK: recording

    private static int Record(string[] args)
    {
        string output = null, at = "0,0", region = null, handle = null;
        var demo = false;
        for (var i = 1; i < args.Length; i++)
        {
            switch (args[i])
            {
                case "--out": output = args[++i]; break;
                case "--at": at = args[++i]; break;
                case "--region": region = args[++i]; break;
                case "--window": handle = args[++i]; break;
                case "--demo": demo = true; break;
            }
        }
        if (output == null) throw new ArgumentException("Faltou o arquivo de saída.");

        double scale;
        Func<RecordingSourceBase> source;
        int width, height;
        if (handle != null)
        {
            window = new IntPtr(long.Parse(handle, CultureInfo.InvariantCulture));
            if (!Native.IsWindow(window)) throw new InvalidOperationException("Essa janela não está mais aberta.");
            if (Native.IsIconic(window)) Native.ShowWindow(window, 9);
            Native.SetForegroundWindow(window);
            Thread.Sleep(300);
            area = Bounds(window);
            width = area.Width;
            height = area.Height;
            var dpi = Native.GetDpiForWindow(window);
            scale = dpi > 0 ? dpi / 96.0 : 1;
            source = () => new WindowRecordingSource(window) { IsCursorCaptureEnabled = false, IsBorderRequired = false };
        }
        else
        {
            var point = Numbers(at);
            var monitor = Native.MonitorFromPoint(new Native.POINT { X = point[0], Y = point[1] }, 2);
            var info = new Native.MONITORINFOEX { Size = Marshal.SizeOf(typeof(Native.MONITORINFOEX)) };
            if (!Native.GetMonitorInfo(monitor, ref info)) throw new InvalidOperationException("Não achei a tela.");
            uint dpiX, dpiY;
            scale = Native.GetDpiForMonitor(monitor, 0, out dpiX, out dpiY) == 0 ? dpiX / 96.0 : 1;
            area = info.Monitor;
            ScreenRect crop = null;
            if (region != null)
            {
                var r = Numbers(region);
                var left = Math.Max(0, Math.Min(r[0], area.Width - 16));
                var top = Math.Max(0, Math.Min(r[1], area.Height - 16));
                var w = Math.Max(16, Math.Min(r[2], area.Width - left)) / 2 * 2;
                var h = Math.Max(16, Math.Min(r[3], area.Height - top)) / 2 * 2;
                crop = new ScreenRect(left, top, w, h);
                area = new Native.RECT
                {
                    Left = area.Left + left, Top = area.Top + top,
                    Right = area.Left + left + w, Bottom = area.Top + top + h
                };
            }
            width = area.Width;
            height = area.Height;
            var device = info.Device;
            source = () =>
            {
                var display = new DisplayRecordingSource(device) { IsCursorCaptureEnabled = false };
                if (crop != null) display.SourceRect = crop;
                return display;
            };
        }
        width = width / 2 * 2;
        height = height / 2 * 2;

        // The graphics card encoder first; computers without a usable one get the software one.
        Recorder recorder = null;
        foreach (var hardware in new[] { true, false })
        {
            failure = null;
            Started.Reset();
            Finished.Reset();
            recorder = Create(source(), width, height, hardware);
            recorder.Record(output);
            var waited = Stopwatch.StartNew();
            while (!Started.IsSet && !Finished.IsSet && waited.ElapsedMilliseconds < 8000) Thread.Sleep(10);
            if (Started.IsSet) break;
            Console.Error.WriteLine("start failed (hardware=" + hardware + "): " + failure);
            if (!Finished.IsSet) recorder.Stop();
            Finished.Wait(5000);
            recorder.Dispose();
            recorder = null;
        }
        if (recorder == null) throw new InvalidOperationException("Não consegui iniciar a gravação. " + failure);

        Clock.Restart();
        Emit("{\"type\":\"started\",\"t0\":" + DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() + "}");

        Native.timeBeginPeriod(1);
        var hooks = new Thread(ClickLoop) { IsBackground = true };
        hooks.Start();
        var mouse = new Thread(MouseLoop) { IsBackground = true };
        mouse.Start();
        if (demo) new Thread(Demo) { IsBackground = true }.Start();

        var reader = new Thread(() =>
        {
            string line;
            while ((line = Console.ReadLine()) != null && line.Trim() != "stop") { }
            stopping = true;
        }) { IsBackground = true };
        reader.Start();

        while (!stopping && !Finished.IsSet) Thread.Sleep(20);
        stopping = true;
        var duration = Clock.Elapsed.TotalSeconds;
        if (!Finished.IsSet) recorder.Stop();
        if (!Finished.Wait(60000)) failure = "O vídeo não terminou de salvar.";
        mouse.Join(500);
        Native.timeEndPeriod(1);
        recorder.Dispose();
        if (failure != null) throw new InvalidOperationException(failure);

        Emit(string.Format(CultureInfo.InvariantCulture,
            "{{\"type\":\"stopped\",\"duration\":{0:0.###},\"width\":{1},\"height\":{2},\"pointWidth\":{3:0.##}}}",
            duration, width, height, width / scale));
        return 0;
    }

    private static Recorder Create(RecordingSourceBase source, int width, int height, bool hardware)
    {
        var options = new RecorderOptions
        {
            SourceOptions = new SourceOptions { RecordingSources = new List<RecordingSourceBase> { source } },
            OutputOptions = new OutputOptions { OutputFrameSize = new ScreenSize(width, height) },
            AudioOptions = new AudioOptions { IsAudioEnabled = false },
            MouseOptions = new MouseOptions { IsMousePointerEnabled = false },
            VideoEncoderOptions = new VideoEncoderOptions
            {
                Framerate = Fps,
                IsFixedFramerate = true,
                Bitrate = (int)Math.Max(8000000, Math.Min(40000000, width * (double)height * Fps * 0.12)),
                IsHardwareEncodingEnabled = hardware,
                Encoder = new H264VideoEncoder
                {
                    EncoderProfile = H264Profile.High,
                    BitrateMode = H264BitrateControlMode.UnconstrainedVBR
                }
            }
        };
        var recorder = Recorder.CreateRecorder(options);
        recorder.OnFrameRecorded += (s, e) => Started.Set();
        recorder.OnRecordingComplete += (s, e) => Finished.Set();
        recorder.OnRecordingFailed += (s, e) =>
        {
            failure = e.Error;
            Finished.Set();
        };
        return recorder;
    }

    // MARK: mouse

    private static void Position(Native.POINT point, out double x, out double y)
    {
        var r = window != IntPtr.Zero ? Bounds(window) : area;
        x = (point.X - r.Left) / (double)Math.Max(1, r.Width);
        y = (point.Y - r.Top) / (double)Math.Max(1, r.Height);
    }

    private static void MouseLoop()
    {
        double lastX = double.NaN, lastY = double.NaN, lastT = -1;
        while (!stopping)
        {
            Native.POINT point;
            if (Native.GetCursorPos(out point))
            {
                double x, y;
                Position(point, out x, out y);
                var t = Clock.Elapsed.TotalSeconds;
                if (x != lastX || y != lastY || t - lastT > 0.25)
                {
                    Emit(string.Format(CultureInfo.InvariantCulture,
                        "{{\"type\":\"mouse\",\"t\":{0:0.###},\"x\":{1:0.#####},\"y\":{2:0.#####}}}", t, x, y));
                    lastX = x;
                    lastY = y;
                    lastT = t;
                }
            }
            Thread.Sleep(1000 / Fps);
        }
    }

    private static Native.HookProc hookProc; // kept alive while the hook is installed
    private static bool pressed;

    private static void ClickLoop()
    {
        hookProc = (code, message, data) =>
        {
            var kind = message.ToInt32();
            var down = kind == 0x201 || kind == 0x204;
            var up = kind == 0x202 || kind == 0x205;
            if (code >= 0 && !stopping && (down || up))
            {
                var info = (Native.MSLLHOOKSTRUCT)Marshal.PtrToStructure(data, typeof(Native.MSLLHOOKSTRUCT));
                double x, y;
                Position(info.Point, out x, out y);
                var inside = x >= 0 && x <= 1 && y >= 0 && y <= 1;
                if ((down && inside) || (up && pressed))
                {
                    pressed = down;
                    Emit(string.Format(CultureInfo.InvariantCulture,
                        "{{\"type\":\"{0}\",\"t\":{1:0.###},\"x\":{2:0.#####},\"y\":{3:0.#####}}}",
                        down ? "down" : "up", Clock.Elapsed.TotalSeconds, x, y));
                }
            }
            return Native.CallNextHookEx(IntPtr.Zero, code, message, data);
        };
        Native.SetWindowsHookEx(14, hookProc, Native.GetModuleHandle(null), 0);
        Native.MSG msg;
        while (Native.GetMessage(out msg, IntPtr.Zero, 0, 0) > 0) { }
    }

    /// <summary>For the automated test only: moves the mouse in a curve and clicks twice.</summary>
    private static void Demo()
    {
        var watch = Stopwatch.StartNew();
        var clicks = 0;
        while (!stopping)
        {
            var t = watch.Elapsed.TotalSeconds;
            Native.SetCursorPos(area.Left + (int)(area.Width * (0.5 + 0.3 * Math.Sin(t))),
                area.Top + (int)(area.Height * (0.45 + 0.25 * Math.Cos(t * 0.8))));
            if ((clicks == 0 && t > 1.5) || (clicks == 1 && t > 4))
            {
                clicks++;
                Native.mouse_event(2, 0, 0, 0, IntPtr.Zero);
                Thread.Sleep(60);
                Native.mouse_event(4, 0, 0, 0, IntPtr.Zero);
            }
            Thread.Sleep(16);
        }
    }

    // MARK: helpers

    private static int[] Numbers(string text)
    {
        var parts = text.Split(',');
        var result = new int[parts.Length];
        for (var i = 0; i < parts.Length; i++) result[i] = int.Parse(parts[i], CultureInfo.InvariantCulture);
        return result;
    }

    private static void Emit(string line)
    {
        lock (OutputLock)
        {
            Console.Out.WriteLine(line);
            Console.Out.Flush();
        }
    }

    private static string Quote(string text)
    {
        var result = new StringBuilder("\"");
        foreach (var c in text ?? "")
        {
            if (c == '"' || c == '\\') result.Append('\\').Append(c);
            else if (c < ' ') result.Append("\\u").Append(((int)c).ToString("x4"));
            else result.Append(c);
        }
        return result.Append('"').ToString();
    }
}

internal static class Native
{
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT
    {
        public int Left, Top, Right, Bottom;
        public int Width { get { return Right - Left; } }
        public int Height { get { return Bottom - Top; } }
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X, Y; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct MONITORINFOEX
    {
        public int Size;
        public RECT Monitor;
        public RECT Work;
        public uint Flags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Device;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MSLLHOOKSTRUCT
    {
        public POINT Point;
        public uint MouseData, Flags, Time;
        public IntPtr Extra;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MSG
    {
        public IntPtr Window;
        public uint Message;
        public IntPtr WParam, LParam;
        public uint Time;
        public POINT Point;
    }

    public delegate bool EnumProc(IntPtr window, IntPtr data);
    public delegate IntPtr HookProc(int code, IntPtr message, IntPtr data);

    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc proc, IntPtr data);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr window, int command);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr window, int index);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr window, StringBuilder text, int max);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr window, out RECT rect);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern IntPtr MonitorFromPoint(POINT point, uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern bool GetMonitorInfo(IntPtr monitor, ref MONITORINFOEX info);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT point);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, int x, int y, uint data, IntPtr extra);
    [DllImport("user32.dll")] public static extern IntPtr SetWindowsHookEx(int id, HookProc proc, IntPtr module, uint thread);
    [DllImport("user32.dll")] public static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr message, IntPtr data);
    [DllImport("user32.dll")] public static extern int GetMessage(out MSG message, IntPtr window, uint min, uint max);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr GetModuleHandle(string name);
    [DllImport("shcore.dll")] public static extern int GetDpiForMonitor(IntPtr monitor, int type, out uint x, out uint y);
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr window, int attribute, out RECT value, int size);
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr window, int attribute, out int value, int size);
    [DllImport("winmm.dll")] public static extern uint timeBeginPeriod(uint milliseconds);
    [DllImport("winmm.dll")] public static extern uint timeEndPeriod(uint milliseconds);
}
