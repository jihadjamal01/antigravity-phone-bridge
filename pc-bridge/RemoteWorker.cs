using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

class RemoteWorker {
  [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT lpPoint);
  [DllImport("user32.dll")] static extern bool GetCursorInfo(out CURSORINFO pci);
  [DllImport("user32.dll")] static extern bool DrawIcon(IntPtr hDC, int X, int Y, IntPtr hIcon);
  [DllImport("user32.dll")] static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);
  [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
  [StructLayout(LayoutKind.Sequential)] struct POINT { public int X; public int Y; }
  [StructLayout(LayoutKind.Sequential)] struct CURSORINFO { public int cbSize; public int flags; public IntPtr hCursor; public POINT ptScreenPos; }
  [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx; public int dy; public int mouseData; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
  [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT { public ushort wVk; public ushort wScan; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
  [StructLayout(LayoutKind.Explicit)] struct INPUTUNION { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
  [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public INPUTUNION u; }

  static void MouseFlags(uint flags, int data = 0) {
    var inp = new[] { new INPUT { type = 0, u = new INPUTUNION { mi = new MOUSEINPUT { dwFlags = flags, mouseData = data } } } };
    SendInput(1, inp, Marshal.SizeOf(typeof(INPUT)));
  }

  static void KeyVk(ushort vk, bool up) {
    var inp = new[] { new INPUT { type = 1, u = new INPUTUNION { ki = new KEYBDINPUT { wVk = vk, dwFlags = up ? 2u : 0u } } } };
    SendInput(1, inp, Marshal.SizeOf(typeof(INPUT)));
  }

  static void TypeUnicode(string txt) {
    foreach (char ch in txt) {
      var inputs = new[] {
        new INPUT { type = 1, u = new INPUTUNION { ki = new KEYBDINPUT { wScan = ch, dwFlags = 4u } } },
        new INPUT { type = 1, u = new INPUTUNION { ki = new KEYBDINPUT { wScan = ch, dwFlags = 6u } } }
      };
      SendInput(2, inputs, Marshal.SizeOf(typeof(INPUT)));
    }
  }

  static void Main() {
    SetProcessDPIAware();
    var jpegCodec = ImageCodecInfo.GetImageEncoders().First(c => c.MimeType == "image/jpeg");
    string line;
    while ((line = Console.ReadLine()) != null) {
      var parts = line.Split('|');
      var cmd = parts[0];
      try {
        if (cmd == "SNAP") {
          long q = long.Parse(parts[1]);
          int maxW = parts.Length > 2 ? int.Parse(parts[2]) : 0;
          var b = SystemInformation.VirtualScreen;
          using (var bmp = new Bitmap(b.Width, b.Height))
          using (var g = Graphics.FromImage(bmp))
          using (var ms = new MemoryStream())
          using (var ep = new EncoderParameters(1)) {
            g.CopyFromScreen(b.Left, b.Top, 0, 0, bmp.Size);
            CURSORINFO ci = new CURSORINFO { cbSize = Marshal.SizeOf(typeof(CURSORINFO)) };
            if (GetCursorInfo(out ci) && (ci.flags & 1) != 0) {
              IntPtr hdc = g.GetHdc();
              DrawIcon(hdc, ci.ptScreenPos.X - b.Left, ci.ptScreenPos.Y - b.Top, ci.hCursor);
              g.ReleaseHdc(hdc);
            }
            ep.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, q);
            if (maxW > 0 && b.Width > maxW) {
              int targetH = (int)Math.Round(b.Height * (maxW / (double)b.Width));
              using (var scaled = new Bitmap(maxW, targetH))
              using (var sg = Graphics.FromImage(scaled)) {
                sg.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.Bilinear;
                sg.DrawImage(bmp, 0, 0, maxW, targetH);
                scaled.Save(ms, jpegCodec, ep);
              }
            } else {
              bmp.Save(ms, jpegCodec, ep);
            }
            string b64 = Convert.ToBase64String(ms.ToArray());
            Console.WriteLine("OK|" + b.Width + "|" + b.Height + "|" + b.Left + "|" + b.Top + "|" + b64);
          }
        } else if (cmd == "CLICK") {
          SetCursorPos(int.Parse(parts[1]), int.Parse(parts[2]));
          MouseFlags(0x0002);
          MouseFlags(0x0004);
          Console.WriteLine("OK");
        } else if (cmd == "DBLCLICK") {
          SetCursorPos(int.Parse(parts[1]), int.Parse(parts[2]));
          MouseFlags(0x0002);
          MouseFlags(0x0004);
          Thread.Sleep(40);
          MouseFlags(0x0002);
          MouseFlags(0x0004);
          Console.WriteLine("OK");
        } else if (cmd == "RCLICK") {
          SetCursorPos(int.Parse(parts[1]), int.Parse(parts[2]));
          MouseFlags(0x0008);
          MouseFlags(0x0010);
          Console.WriteLine("OK");
        } else if (cmd == "MOVE") {
          SetCursorPos(int.Parse(parts[1]), int.Parse(parts[2]));
          Console.WriteLine("OK");
        } else if (cmd == "MOVEREL") {
          POINT p;
          GetCursorPos(out p);
          SetCursorPos(p.X + int.Parse(parts[1]), p.Y + int.Parse(parts[2]));
          Console.WriteLine("OK");
        } else if (cmd == "CLICKCUR") {
          MouseFlags(0x0002);
          MouseFlags(0x0004);
          Console.WriteLine("OK");
        } else if (cmd == "RCLICKCUR") {
          MouseFlags(0x0008);
          MouseFlags(0x0010);
          Console.WriteLine("OK");
        } else if (cmd == "SCROLL") {
          MouseFlags(0x0800, int.Parse(parts[1]));
          Console.WriteLine("OK");
        } else if (cmd == "TEXT") {
          string txt = Encoding.UTF8.GetString(Convert.FromBase64String(parts[1]));
          TypeUnicode(txt);
          Console.WriteLine("OK");
        } else if (cmd == "KEY") {
          SendKeys.SendWait(parts[1]);
          Console.WriteLine("OK");
        } else if (cmd == "VK") {
          // Format: VK|mod1,mod2|vkCode  (e.g. VK|0x5B|0x44 for Win+D, or VK||0x5B for Win)
          var mods = parts[1].Split(new[] { ',' }, StringSplitOptions.RemoveEmptyEntries)
            .Select(s => Convert.ToUInt16(s, 16)).ToArray();
          foreach (var m in mods) KeyVk(m, false);
          if (parts.Length > 2 && !string.IsNullOrEmpty(parts[2])) {
            ushort vk = Convert.ToUInt16(parts[2], 16);
            KeyVk(vk, false);
            KeyVk(vk, true);
          }
          for (int i = mods.Length - 1; i >= 0; i--) KeyVk(mods[i], true);
          Console.WriteLine("OK");
        } else {
          Console.WriteLine("ERR|unknown");
        }
      } catch (Exception ex) {
        Console.WriteLine("ERR|" + ex.Message.Replace('\n', ' ').Replace('\r', ' '));
      }
    }
  }
}
