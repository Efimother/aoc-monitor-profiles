// DDC/CI-управление монитором (поверх nvi2c.cs или dxva2), фоновое применение профилей, плашка поверх окон, горячие клавиши.
// Подключается из MonitorProfiles.ps1 через Add-Type (C# 5, Windows PowerShell 5.1).
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

namespace MonProf
{
    public class ApplyResult
    {
        public bool Ok;
        public int Ms;
        public string Detail = "";
    }

    // Идентификатор настройки: 0x00–0xFF — стандартный VCP, 0x100 + N — элемент N фирменной страницы AOC,
    // 0x200 — DCB Mode (виртуальная: пять взаимоисключающих флажков AOC 0x21–0x25, значение 0 = Off, 1–5 = номер флажка).
    public static class Ddc
    {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct PM { public IntPtr h; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string d; }
        delegate bool EnumProc(IntPtr hMon, IntPtr hdc, IntPtr r, IntPtr p);

        [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, EnumProc cb, IntPtr p);
        [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
        [DllImport("dxva2.dll")] static extern bool GetNumberOfPhysicalMonitorsFromHMONITOR(IntPtr h, out uint n);
        [DllImport("dxva2.dll")] static extern bool GetPhysicalMonitorsFromHMONITOR(IntPtr h, uint n, [Out] PM[] a);
        [DllImport("dxva2.dll")] static extern bool DestroyPhysicalMonitors(uint n, PM[] a);
        [DllImport("dxva2.dll")] static extern bool GetVCPFeatureAndVCPFeatureReply(IntPtr h, byte code, IntPtr t, out uint cur, out uint max);
        [DllImport("dxva2.dll")] static extern bool SetVCPFeature(IntPtr h, byte code, uint val);

        static readonly object gate = new object();
        static List<PM[]> opened = new List<PM[]>();
        static IntPtr target = IntPtr.Zero;

        // Основной канал — сырой I2C через драйвер NVIDIA: он видит страницу AOC и сверяет код в ответе.
        // Запасной — dxva2 (только стандартный VCP), если NvAPI недоступен.
        static int nvState; // 0 — не проверяли, 1 — есть, 2 — нет
        public static bool UseNv { get { if (nvState == 0) nvState = Nv.Init() == null ? 1 : 2; return nvState == 1; } }
        public static string Channel { get { return UseNv ? "NVIDIA I2C" : "dxva2 (без настроек AOC)"; } }

        // ---- dxva2 ----
        static bool Find()
        {
            foreach (var a in opened) DestroyPhysicalMonitors((uint)a.Length, a);
            opened = new List<PM[]>();
            target = IntPtr.Zero;
            EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (hm, a, b, c) =>
            {
                uint n;
                if (GetNumberOfPhysicalMonitorsFromHMONITOR(hm, out n) && n > 0)
                {
                    var arr = new PM[n];
                    if (GetPhysicalMonitorsFromHMONITOR(hm, n, arr)) opened.Add(arr);
                }
                return true;
            }, IntPtr.Zero);
            for (int round = 0; round < 4; round++)
                foreach (var arr in opened) foreach (var pm in arr)
                {
                    uint cur, max;
                    if (GetVCPFeatureAndVCPFeatureReply(pm.h, 0x10, IntPtr.Zero, out cur, out max)) { target = pm.h; return true; }
                }
            if (opened.Count == 1 && opened[0].Length == 1) { target = opened[0][0].h; return true; }
            return false;
        }
        static bool Ensure() { return target != IntPtr.Zero || Find(); }

        // ---- общий слой ----
        // {значение, максимум} или null
        public const int DcbId = 0x200;

        static int[] ReadFull(int id, int tries)
        {
            if (id == DcbId)
            {
                if (!UseNv) return null;
                int on = 0;
                for (int k = 1; k <= 5; k++)
                {
                    var f = Nv.Get(true, (byte)(0x20 + k), Math.Max(tries, 4));
                    if (f == null || f[0] < 0) return null;
                    if (f[0] != 0) on = k;
                }
                return new int[] { on, 5 };
            }
            if (UseNv)
            {
                var v = Nv.Get(id >= 0x100, (byte)id, tries);
                return (v == null || v[0] < 0) ? null : v;
            }
            if (id >= 0x100 || !Ensure()) return null;
            for (int i = 0; i < tries; i++)
            {
                uint cur, max;
                if (GetVCPFeatureAndVCPFeatureReply(target, (byte)id, IntPtr.Zero, out cur, out max)) return new int[] { (int)cur, (int)max };
            }
            return null;
        }
        static int Read(int id, int tries) { var v = ReadFull(id, tries); return v == null ? -1 : v[0]; }

        // Режимы: меняют другие настройки и требуют времени на перестройку картинки.
        // 0x14 Color Temp, 0xDC Game Mode, AOC 0x11 Eco, 0x13 DCR, 0x52 HDR Mode, 0x59 LowBlue.
        static bool IsMode(int id) { return id == 0x14 || id == 0xDC || id == 0x111 || id == 0x113 || id == 0x152 || id == 0x159; }
        const int ModeSettleMs = 450, DeadlineMs = 12000, MaxWrites = 6;
        public static volatile bool Abort; // поднять, чтобы прервать фоновую досверку

        static void Write(int id, uint val)
        {
            if (id == DcbId)
            {
                if (!UseNv) return;
                if (val >= 1 && val <= 5) Nv.Set(true, (byte)(0x20 + val), 1);
                else for (int k = 1; k <= 5; k++) Nv.Set(true, (byte)(0x20 + k), 0);   // выключаем все флажки
                Thread.Sleep(150);
                return;
            }
            if (UseNv) Nv.Set(id >= 0x100, (byte)id, (int)val);
            else if (id < 0x100 && Ensure()) SetVCPFeature(target, (byte)id, val);
            if (IsMode(id)) Thread.Sleep(ModeSettleMs);
        }

        public static int[] GetRaw(int id, int tries) { lock (gate) { return ReadFull(id, tries); } }

        // Опрос набора настроек. Ключ — идентификатор, значение — {текущее, максимум}.
        public static Dictionary<int, int[]> Scan(int[] ids, int tries)
        {
            var result = new Dictionary<int, int[]>();
            foreach (int id in ids)
            {
                var v = GetRaw(id, tries);
                if (v != null) result[id] = v;
            }
            return result;
        }

        // Запись одной настройки с проверкой чтением. Возвращает прочитанное значение (или -1).
        public static int SetVerified(int id, uint val)
        {
            lock (gate)
            {
                int last = -1;
                for (int attempt = 0; attempt < 5; attempt++)
                {
                    Write(id, val);
                    if (!IsMode(id)) Thread.Sleep(120);
                    int r = Read(id, 6);
                    if (r >= 0) last = r;
                    if (r == (int)val) { known[id] = r; return r; }
                }
                known.Remove(id);
                return last;
            }
        }

        // Последние подтверждённые значения: позволяют не писать то, что уже стоит.
        static readonly Dictionary<int, int> known = new Dictionary<int, int>();

        static string Tag(int id) { return (id >= 0x200 ? "D" : id >= 0x100 ? "A" : "V") + (id & 0xFF).ToString("X2"); }

        // Читает значения из набора todo обратно и дописывает потерянное, пока всё не совпадёт,
        // не выйдет время или монитор не откажет MaxWrites раз (такая настройка сейчас заблокирована режимом).
        static int VerifyLoop(int[] ids, uint[] values, bool[] todo, bool[] verified, bool[] gaveUp, int[] writes, Stopwatch sw, bool abortable)
        {
            int left = 0, silent = 0;
            for (int k = 0; k < ids.Length; k++) if (todo[k] && !verified[k] && !gaveUp[k]) left++;
            while (left > 0 && sw.ElapsedMilliseconds < DeadlineMs)
            {
                for (int k = 0; k < ids.Length && sw.ElapsedMilliseconds < DeadlineMs; k++)
                {
                    if (!todo[k] || verified[k] || gaveUp[k]) continue;
                    if (abortable && Abort) return left;
                    int cur = Read(ids[k], 1);
                    if (cur == (int)values[k]) { verified[k] = true; known[ids[k]] = cur; left--; silent = 0; }
                    else if (cur >= 0)
                    {
                        known[ids[k]] = cur; silent = 0;
                        if (writes[k] >= MaxWrites) { gaveUp[k] = true; left--; continue; }
                        Write(ids[k], values[k]); writes[k]++;
                        if (IsMode(ids[k]))
                        {
                            // смена режима переписывает яркость, Shadow Control и т.п. — остальное проверяем заново
                            for (int j = 0; j < ids.Length; j++)
                            {
                                if (IsMode(ids[j]) || gaveUp[j]) continue;
                                if (!todo[j] || verified[j]) left++;
                                todo[j] = true; verified[j] = false; known.Remove(ids[j]);
                            }
                        }
                    }
                    else if (++silent == 40 && !UseNv) { silent = 0; Find(); } // хэндл dxva2 мог устареть (сон, переподключение)
                }
            }
            return left;
        }

        static string Report(int[] ids, bool[] todo, bool[] verified, int[] writes)
        {
            var sb = new StringBuilder();
            for (int k = 0; k < ids.Length; k++)
                sb.AppendFormat("{0}:{1}{2} ", Tag(ids[k]), !todo[k] ? "-" : verified[k] ? (writes[k] == 0 ? "=" : "w") : "FAIL", writes[k] == 0 ? "" : writes[k].ToString());
            return sb.ToString().Trim();
        }

        // Быстрое применение профиля.
        // Фаза A: режимы по порядку — читаем, при расхождении пишем и ждём подтверждения (они меняют остальные настройки).
        // Фаза B: сразу пишем остальные значения, которые отличаются от последнего подтверждённого состояния,
        //         затем читаем записанное обратно и дописываем потерянное.
        // Значения, которые по нашим сведениям уже стоят, досверяет Reconcile — уже после сообщения пользователю.
        public static ApplyResult ApplyVerified(int[] ids, uint[] values)
        {
            var res = new ApplyResult();
            var sw = Stopwatch.StartNew();
            int n = ids.Length;
            var writes = new int[n]; var verified = new bool[n]; var todo = new bool[n]; var gaveUp = new bool[n];
            lock (gate)
            {
                if (!UseNv && !Ensure()) { res.Detail = "монитор не найден"; res.Ms = (int)sw.ElapsedMilliseconds; return res; }
                bool modeChanged = false;
                for (int k = 0; k < n; k++)
                {
                    if (!IsMode(ids[k])) continue;
                    int kv;
                    if (known.TryGetValue(ids[k], out kv) && kv == (int)values[k]) continue;
                    todo[k] = true;
                    while (!verified[k] && !gaveUp[k] && sw.ElapsedMilliseconds < DeadlineMs)
                    {
                        int cur = Read(ids[k], 1);
                        if (cur == (int)values[k]) { verified[k] = true; known[ids[k]] = cur; }
                        else if (cur >= 0)
                        {
                            if (writes[k] >= MaxWrites) { gaveUp[k] = true; break; }
                            Write(ids[k], values[k]); writes[k]++; modeChanged = true;
                        }
                    }
                }
                for (int k = 0; k < n; k++)
                {
                    if (IsMode(ids[k])) continue;
                    if (modeChanged) known.Remove(ids[k]);
                    int kv;
                    if (known.TryGetValue(ids[k], out kv) && kv == (int)values[k]) continue;
                    todo[k] = true;
                    Write(ids[k], values[k]); writes[k]++;
                }
                VerifyLoop(ids, values, todo, verified, gaveUp, writes, sw, false);
                bool all = true;
                for (int k = 0; k < n; k++) if (todo[k] && !verified[k]) all = false;
                res.Ok = all;
            }
            res.Detail = Report(ids, todo, verified, writes);
            res.Ms = (int)sw.ElapsedMilliseconds;
            return res;
        }

        // AOC 0x58 Shadow Control (шаг 10). Пользователь заметил: при 40 картинка как при 50, пока не сделать 40→50→40.
        static bool IsSticky(int id) { return id == 0x158; }

        // Первая версия (паузы 120 мс, сразу после записи профиля) не помогла: быструю пару монитор, видимо,
        // не замечает, а фоновая дозапись Gamma/режимов после неё снова сбрасывает обработку теней.
        // Поэтому толчок делается последним (в конце Reconcile) и медленно, как руками.
        const int NudgeHoldMs = 900, NudgeSettleMs = 500;

        static bool Nudge(int id, int target)
        {
            int alt = target <= 90 ? target + 10 : target - 10;
            for (int attempt = 0; attempt < 3; attempt++)
            {
                if (Abort) return false;
                Write(id, (uint)alt);
                Thread.Sleep(150);
                if (Read(id, 3) != alt) { Write(id, (uint)alt); Thread.Sleep(150); }
                Thread.Sleep(NudgeHoldMs);
                Write(id, (uint)target);
                Thread.Sleep(NudgeSettleMs);
                for (int r = 0; r < 4; r++)
                {
                    int cur = Read(id, 2);
                    if (cur == target) { known[id] = target; return true; }
                    if (cur >= 0) { Write(id, (uint)target); Thread.Sleep(120); }
                }
            }
            known.Remove(id);
            return false;
        }

        // Досверка всего набора: ловит случаи, когда настройки поменяли кнопками монитора. Прерывается флагом Abort.
        public static ApplyResult Reconcile(int[] ids, uint[] values)
        {
            var res = new ApplyResult();
            var sw = Stopwatch.StartNew();
            int n = ids.Length;
            var writes = new int[n]; var verified = new bool[n]; var todo = new bool[n]; var gaveUp = new bool[n];
            for (int k = 0; k < n; k++) todo[k] = true;
            lock (gate)
            {
                if (!UseNv && !Ensure()) { res.Detail = "монитор не найден"; return res; }
                res.Ok = VerifyLoop(ids, values, todo, verified, gaveUp, writes, sw, true) == 0;
                for (int k = 0; k < n; k++) if (gaveUp[k]) res.Ok = false;
                // «Липкие» настройки — в самом конце, когда никакие другие записи их уже не собьют.
                for (int k = 0; k < n && !Abort; k++)
                {
                    if (!IsSticky(ids[k]) || gaveUp[k]) continue;
                    if (!Nudge(ids[k], (int)values[k])) res.Ok = false;
                    writes[k] += 2;
                }
            }
            int fixedCount = 0; for (int k = 0; k < n; k++) if (writes[k] > 0) fixedCount++;
            res.Detail = (fixedCount > 0 ? "исправлено " + fixedCount + ": " : "") + Report(ids, todo, verified, writes);
            res.Ms = (int)sw.ElapsedMilliseconds;
            return res;
        }
    }

    // Применяет профили в фоне. При серии запросов выполняется последний.
    public class Applier
    {
        public event Action<string, bool, string, int> Finished; // вызывается в UI-потоке
        public event Action<string, string> Reconciled;          // досверка что-то исправила или не смогла
        readonly Control ui;
        readonly object gate = new object();
        string pName; int[] pCodes; uint[] pVals; bool running;

        public Applier() { ui = new Control(); var h = ui.Handle; }

        public void Request(string name, int[] codes, uint[] vals)
        {
            lock (gate)
            {
                pName = name; pCodes = codes; pVals = vals;
                Ddc.Abort = true; // новая команда важнее фоновой досверки
                if (running) return;
                running = true;
            }
            ThreadPool.QueueUserWorkItem(Work);
        }

        void Work(object state)
        {
            while (true)
            {
                string n; int[] c; uint[] v;
                lock (gate)
                {
                    if (pName == null) { running = false; return; }
                    n = pName; c = pCodes; v = pVals; pName = null;
                    Ddc.Abort = false;
                }
                ApplyResult r;
                try { r = Ddc.ApplyVerified(c, v); }
                catch (Exception ex) { r = new ApplyResult(); r.Detail = ex.Message; }
                var rr = r; var nn = n;
                try { ui.BeginInvoke((MethodInvoker)delegate { if (Finished != null) Finished(nn, rr.Ok, rr.Detail, rr.Ms); }); } catch { }
                if (!r.Ok) continue;
                try
                {
                    var q = Ddc.Reconcile(c, v);
                    if (!Ddc.Abort && (!q.Ok || q.Detail.StartsWith("исправлено")))
                    {
                        var qd = (q.Ok ? "" : "НЕ ДОСВЕРЕНО ") + q.Detail;
                        ui.BeginInvoke((MethodInvoker)delegate { if (Reconciled != null) Reconciled(nn, qd); });
                    }
                }
                catch { }
            }
        }
    }

    // Маленькая плашка поверх всех окон: не забирает фокус и пропускает клики.
    public class Osd : Form
    {
        readonly System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer();
        string message = "";
        Color accent = Color.Gray;
        readonly Font font = new Font("Segoe UI Semibold", 13f);

        public Osd()
        {
            FormBorderStyle = FormBorderStyle.None; ShowInTaskbar = false; TopMost = true;
            StartPosition = FormStartPosition.Manual; BackColor = Color.FromArgb(26, 27, 30);
            Opacity = 0.93; DoubleBuffered = true;
            timer.Tick += delegate { timer.Stop(); Hide(); };
        }

        protected override bool ShowWithoutActivation { get { return true; } }

        protected override CreateParams CreateParams
        {
            get
            {
                var cp = base.CreateParams;
                cp.ExStyle |= 0x08000000 /*NOACTIVATE*/ | 0x80 /*TOOLWINDOW*/ | 0x20 /*TRANSPARENT*/ | 0x8 /*TOPMOST*/;
                return cp;
            }
        }

        // kind: 0 — в процессе, 1 — готово, 2 — ошибка. ms = 0 — не скрывать.
        public void ShowMessage(string text, int kind, int ms)
        {
            message = text;
            accent = kind == 1 ? Color.FromArgb(70, 200, 110) : kind == 2 ? Color.FromArgb(235, 90, 80) : Color.FromArgb(240, 180, 60);
            float scale; SizeF sz;
            using (var g = CreateGraphics()) { scale = g.DpiX / 96f; sz = g.MeasureString(message, font); }
            int pad = (int)(18 * scale), dot = (int)(14 * scale);
            int w = (int)sz.Width + pad * 2 + dot + (int)(10 * scale), h = (int)sz.Height + (int)(22 * scale);
            var area = Screen.PrimaryScreen.WorkingArea;
            Bounds = new Rectangle(area.Left + (area.Width - w) / 2, area.Bottom - h - (int)(area.Height * 0.09), w, h);
            using (var path = new GraphicsPath())
            {
                int r = h / 2;
                path.AddArc(0, 0, r * 2, h, 90, 180); path.AddArc(w - r * 2, 0, r * 2, h, 270, 180); path.CloseFigure();
                Region = new Region(path);
            }
            Invalidate();
            if (!Visible) Show();
            timer.Stop();
            if (ms > 0) { timer.Interval = ms; timer.Start(); }
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics; g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
            float scale = g.DpiX / 96f;
            int pad = (int)(18 * scale), dot = (int)(14 * scale);
            // светлая обводка, чтобы плашка не сливалась с тёмными окнами
            using (var path = new GraphicsPath())
            using (var pen = new Pen(Color.FromArgb(120, 124, 132), 2f * scale))
            {
                float o = scale, h = Height - 2 * o - 1, w = Width - 2 * o - 1;
                path.AddArc(o, o, h, h, 90, 180); path.AddArc(o + w - h, o, h, h, 270, 180); path.CloseFigure();
                g.DrawPath(pen, path);
            }
            using (var b = new SolidBrush(accent)) g.FillEllipse(b, pad, (Height - dot) / 2, dot, dot);
            var sz = g.MeasureString(message, font);
            g.DrawString(message, font, Brushes.White, pad + dot + (int)(10 * scale), (Height - sz.Height) / 2);
        }
    }

    public class HotkeyWindow : NativeWindow, IDisposable
    {
        [DllImport("user32.dll")] static extern bool RegisterHotKey(IntPtr h, int id, uint mods, uint vk);
        [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr h, int id);
        public event Action<int> Pressed;
        readonly List<int> ids = new List<int>();

        public HotkeyWindow() { CreateHandle(new CreateParams()); }

        public bool Register(int id, uint mods, uint vk)
        {
            bool r = RegisterHotKey(Handle, id, mods | 0x4000 /* MOD_NOREPEAT */, vk);
            if (r) ids.Add(id);
            return r;
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == 0x0312 && Pressed != null) Pressed(m.WParam.ToInt32());
            base.WndProc(ref m);
        }

        public void Dispose()
        {
            foreach (var id in ids) UnregisterHotKey(Handle, id);
            ids.Clear();
            DestroyHandle();
        }
    }
}
