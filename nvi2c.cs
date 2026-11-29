// Прямой канал DDC/CI через драйвер NVIDIA (NvAPI I2C) + фирменная страница AOC (F8 E1).
// Зачем: dxva2 умеет только стандартные VCP и не сверяет код в ответе; настройки меню AOC
// (Eco, Gamma, HDR Mode, Overdrive, LowBlue, Game Mode…) доступны только сырыми пакетами.
// Формат страницы AOC взят из открытого проекта aocctl (MIT/Apache-2.0): чтение 01 F8 E1 <item>,
// ответ 02 rc F8 <item> maxH maxL valH valL, запись 03 F8 E1 <item> valH valL.
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace MonProf
{
    public static class Nv
    {
        [DllImport("nvapi64.dll", EntryPoint = "nvapi_QueryInterface", CallingConvention = CallingConvention.Cdecl)]
        static extern IntPtr QueryInterface(uint id);

        [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int InitD();
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int EnumDispD(uint idx, out IntPtr h);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int OutIdD(IntPtr h, out uint id);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int GpusFromDispD(IntPtr h, [Out] IntPtr[] gpus, out uint cnt);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int I2CD(IntPtr gpu, ref I2CInfo info);

        [StructLayout(LayoutKind.Sequential)]
        struct I2CInfo
        {
            public uint version; public uint displayMask; public byte bIsDDCPort; public byte i2cDevAddress;
            public IntPtr pbI2cRegAddress; public uint regAddrSize; public IntPtr pbData; public uint cbSize;
            public uint i2cSpeed; public int i2cSpeedKhz; public byte portId; public uint bIsPortIdSet;
        }

        static readonly object gate = new object();
        static bool ready; static string initError;
        static IntPtr gpu; static uint outputId;
        static I2CD i2cWrite, i2cRead;
        public static int ReplyDelayMs = 30; // замер: доля успешных чтений (~45%) от задержки не зависит

        static T Fn<T>(uint id) where T : class
        {
            IntPtr p = QueryInterface(id);
            if (p == IntPtr.Zero) throw new Exception("NvAPI: нет функции 0x" + id.ToString("X8"));
            return (T)(object)Marshal.GetDelegateForFunctionPointer(p, typeof(T));
        }

        // Находит первый дисплей NVIDIA и его GPU. Возвращает null при успехе или текст ошибки.
        public static string Init()
        {
            lock (gate)
            {
                if (ready) return null;
                if (initError != null) return initError;
                try
                {
                    int r = Fn<InitD>(0x0150E828)();
                    if (r != 0) throw new Exception("NvAPI_Initialize = " + r);
                    var enumDisp = Fn<EnumDispD>(0x9ABDD40D);
                    var outId = Fn<OutIdD>(0xD995937E);
                    var gpus = Fn<GpusFromDispD>(0x34EF9506);
                    i2cWrite = Fn<I2CD>(0xE812EB07);
                    i2cRead = Fn<I2CD>(0x2FDE12C5);
                    IntPtr h;
                    if (enumDisp(0, out h) != 0) throw new Exception("нет дисплея на видеокарте NVIDIA");
                    if (outId(h, out outputId) != 0) throw new Exception("не удалось получить выход видеокарты");
                    var arr = new IntPtr[64]; uint n;
                    if (gpus(h, arr, out n) != 0 || n == 0) throw new Exception("не удалось получить GPU дисплея");
                    gpu = arr[0];
                    ready = true;
                    return null;
                }
                catch (Exception ex) { initError = ex.Message; return initError; }
            }
        }

        static I2CInfo NewInfo()
        {
            var i = new I2CInfo();
            i.version = (uint)Marshal.SizeOf(typeof(I2CInfo)) | (3u << 16);
            i.displayMask = outputId; i.bIsDDCPort = 1; i.i2cDevAddress = 0x6E;
            i.i2cSpeed = 0xFFFF; i.i2cSpeedKhz = 0;
            return i;
        }

        // Отправляет пакет DDC/CI: 51 (80|len) payload chk
        static int Send(byte[] payload)
        {
            var data = new byte[payload.Length + 2];
            data[0] = (byte)(0x80 | payload.Length);
            Array.Copy(payload, 0, data, 1, payload.Length);
            byte chk = (byte)(0x6E ^ 0x51);
            for (int k = 0; k < data.Length - 1; k++) chk ^= data[k];
            data[data.Length - 1] = chk;
            var reg = new byte[] { 0x51 };
            GCHandle hr = GCHandle.Alloc(reg, GCHandleType.Pinned), hd = GCHandle.Alloc(data, GCHandleType.Pinned);
            try
            {
                var i = NewInfo();
                i.pbI2cRegAddress = hr.AddrOfPinnedObject(); i.regAddrSize = 1;
                i.pbData = hd.AddrOfPinnedObject(); i.cbSize = (uint)data.Length;
                return i2cWrite(gpu, ref i);
            }
            finally { hr.Free(); hd.Free(); }
        }

        // Читает ответ и возвращает полезную нагрузку; null — пусто, битая сумма или ошибка.
        static byte[] Receive(int payloadLen)
        {
            var buf = new byte[payloadLen + 3];
            GCHandle hd = GCHandle.Alloc(buf, GCHandleType.Pinned);
            try
            {
                var i = NewInfo();
                i.pbData = hd.AddrOfPinnedObject(); i.cbSize = (uint)buf.Length;
                if (i2cRead(gpu, ref i) != 0) return null;
            }
            finally { hd.Free(); }
            if (buf[0] != 0x6E || (buf[1] & 0x80) == 0) return null;
            int len = buf[1] & 0x7F;
            if (len == 0 || len + 3 > buf.Length) return null;
            byte chk = 0x50;
            for (int k = 0; k < len + 2; k++) chk ^= buf[k];
            if (chk != buf[len + 2]) return null;
            var p = new byte[len]; Array.Copy(buf, 2, p, 0, len);
            return p;
        }

        // Чтение значения. page = false: стандартный VCP; true: страница AOC.
        // Возвращает {значение, максимум}; {-1, rc} если монитор ответил «не поддерживаю»; null если ответа нет.
        public static int[] Get(bool aoc, byte code, int tries)
        {
            lock (gate)
            {
                if (Init() != null) return null;
                byte[] req = aoc ? new byte[] { 0x01, 0xF8, 0xE1, code } : new byte[] { 0x01, code };
                for (int t = 0; t < tries; t++)
                {
                    if (Send(req) != 0) { Thread.Sleep(40); continue; }
                    Thread.Sleep(ReplyDelayMs);
                    var p = Receive(8);
                    if (p == null || p.Length < 8 || p[0] != 0x02) { Thread.Sleep(30); continue; }
                    // сверяем, что ответ именно на наш запрос (монитор иногда отдаёт ответ на предыдущий)
                    if (aoc) { if (p[2] != 0xF8 || p[3] != code) continue; }
                    else { if (p[2] != code) continue; }
                    if (p[1] != 0x00) return new int[] { -1, p[1] };
                    return new int[] { (p[6] << 8) | p[7], (p[4] << 8) | p[5] };
                }
                return null;
            }
        }

        public static bool Set(bool aoc, byte code, int value)
        {
            lock (gate)
            {
                if (Init() != null) return false;
                byte hi = (byte)(value >> 8), lo = (byte)(value & 0xFF);
                byte[] req = aoc ? new byte[] { 0x03, 0xF8, 0xE1, code, hi, lo } : new byte[] { 0x03, code, hi, lo };
                int r = Send(req);
                Thread.Sleep(40);
                return r == 0;
            }
        }

        // Разведка: отправляет произвольный ЗАПРОС ЧТЕНИЯ (первый байт обязан быть 0x01) и возвращает сырой ответ.
        public static byte[] Query(byte[] req, int tries)
        {
            if (req == null || req.Length < 2 || req[0] != 0x01) throw new ArgumentException("только запросы чтения (01 …)");
            lock (gate)
            {
                if (Init() != null) return null;
                for (int t = 0; t < tries; t++)
                {
                    if (Send(req) != 0) { Thread.Sleep(40); continue; }
                    Thread.Sleep(ReplyDelayMs);
                    var p = Receive(8);
                    if (p == null || p.Length < 4 || p[0] != 0x02) { Thread.Sleep(30); continue; }
                    // ответ должен повторять последний байт запроса (номер элемента), иначе это ответ на прошлый запрос
                    if (p[3] != req[req.Length - 1] && p[2] != req[req.Length - 1]) continue;
                    return p;
                }
                return null;
            }
        }

        // Запись на вторую фирменную страницу TPV/AOC (E2 A0): 03 E2 A0 <item> valH valL.
        // По таблицам G-Menu 3.34: 0x18 Local Dimming (0 Off, 1 On, 2 Weak, 3 Medium, 4 Strong), 0x20 Color Gamut, 0x40 Adaptive Sync.
        // Q27G3XMN на чтение этой страницы отвечает «не поддерживаю», поэтому подтверждения чтением нет.
        public static bool SetE2A0(byte item, int value)
        {
            lock (gate)
            {
                if (Init() != null) return false;
                int r = Send(new byte[] { 0x03, 0xE2, 0xA0, item, (byte)(value >> 8), (byte)(value & 0xFF) });
                Thread.Sleep(60);
                return r == 0;
            }
        }

        // Разведка: то же, но без разбора — сырые байты ответа как есть (только запросы чтения).
        public static byte[] QueryRaw(byte[] req, int replyLen, int delayMs)
        {
            if (req == null || req.Length < 2 || req[0] != 0x01) throw new ArgumentException("только запросы чтения (01 …)");
            lock (gate)
            {
                if (Init() != null) return null;
                if (Send(req) != 0) return null;
                Thread.Sleep(delayMs);
                var buf = new byte[replyLen];
                GCHandle hd = GCHandle.Alloc(buf, GCHandleType.Pinned);
                try
                {
                    var i = NewInfo();
                    i.pbData = hd.AddrOfPinnedObject(); i.cbSize = (uint)buf.Length;
                    int r = i2cRead(gpu, ref i);
                    if (r != 0) return new byte[] { 0xEE, (byte)(r & 0xFF) };
                }
                finally { hd.Free(); }
                return buf;
            }
        }

        // Только чтение: опрос всех элементов страницы (для разведки).
        public static string ScanText(bool aoc, int from, int to, int tries)
        {
            var sb = new StringBuilder();
            string e = Init(); if (e != null) return "Ошибка NvAPI: " + e;
            for (int c = from; c <= to; c++)
            {
                var v = Get(aoc, (byte)c, tries);
                if (v == null || v[0] < 0) continue;
                sb.AppendFormat("{0:X2}={1}/{2}  ", c, v[0], v[1]);
            }
            return sb.ToString();
        }
    }
}
