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
  [DllImport("user32.dll")] static extern void mouse_event(uint flags, int dx, int dy, int data, UIntPtr extra);
  [DllImport("user32.dll")] static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr extra);
  [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
  [StructLayout(LayoutKind.Sequential)] struct POINT { public int X; public int Y; }
  [StructLayout(LayoutKind.Sequential)] struct CURSORINFO { public int cbSize; public int flags; public IntPtr hCursor; public POINT ptScreenPos; }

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
          mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
          mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
          Console.WriteLine("OK");
        } else if (cmd == "DBLCLICK") {
          SetCursorPos(int.Parse(parts[1]), int.Parse(parts[2]));
          mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
          mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
          Thread.Sleep(40);
          mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
          mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
          Console.WriteLine("OK");
        } else if (cmd == "RCLICK") {
          SetCursorPos(int.Parse(parts[1]), int.Parse(parts[2]));
          mouse_event(0x0008, 0, 0, 0, UIntPtr.Zero);
          mouse_event(0x0010, 0, 0, 0, UIntPtr.Zero);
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
          mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
          mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
          Console.WriteLine("OK");
        } else if (cmd == "RCLICKCUR") {
          mouse_event(0x0008, 0, 0, 0, UIntPtr.Zero);
          mouse_event(0x0010, 0, 0, 0, UIntPtr.Zero);
          Console.WriteLine("OK");
        } else if (cmd == "SCROLL") {
          mouse_event(0x0800, 0, 0, int.Parse(parts[1]), UIntPtr.Zero);
          Console.WriteLine("OK");
        } else if (cmd == "TEXT") {
          string txt = Encoding.UTF8.GetString(Convert.FromBase64String(parts[1]));
          var sb = new StringBuilder();
          foreach (char ch in txt) {
            if ("+^%~(){}".IndexOf(ch) >= 0) sb.Append('{').Append(ch).Append('}');
            else sb.Append(ch);
          }
          SendKeys.SendWait(sb.ToString());
          Console.WriteLine("OK");
        } else if (cmd == "KEY") {
          SendKeys.SendWait(parts[1]);
          Console.WriteLine("OK");
        } else if (cmd == "VK") {
          // Format: VK|mod1,mod2|vkCode  (e.g. VK|0x5B|0x44 for Win+D, or VK||0x5B for Win)
          var mods = parts[1].Split(new[] { ',' }, StringSplitOptions.RemoveEmptyEntries)
            .Select(s => Convert.ToByte(s, 16)).ToArray();
          foreach (var m in mods) keybd_event(m, 0, 0, UIntPtr.Zero);
          if (parts.Length > 2 && !string.IsNullOrEmpty(parts[2])) {
            byte vk = Convert.ToByte(parts[2], 16);
            keybd_event(vk, 0, 0, UIntPtr.Zero);
            keybd_event(vk, 0, 2, UIntPtr.Zero);
          }
          for (int i = mods.Length - 1; i >= 0; i--) keybd_event(mods[i], 0, 2, UIntPtr.Zero);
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
