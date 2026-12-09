using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;

namespace SupportTools.PrinterUser {
    public sealed class Session {
        public int SessionId;
        public string Account;
        public long LogonTime;
    }
    public static class Native {
        [StructLayout(LayoutKind.Sequential)] struct WtsSession { public int Id; public IntPtr Station; public int State; }
        [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] struct WtsInfo {
            public int State; public int SessionId;
            public uint IncomingBytes, OutgoingBytes, IncomingFrames, OutgoingFrames, IncomingCompressedBytes, OutgoingCompressedBytes;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string Station;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst=17)] public string Domain;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst=21)] public string User;
            public long ConnectTime, DisconnectTime, LastInputTime, LogonTime, CurrentTime;
        }
        [DllImport("wtsapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)] static extern bool WTSEnumerateSessionsW(IntPtr server, int reserved, int version, out IntPtr data, out int count);
        [DllImport("wtsapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)] static extern bool WTSQuerySessionInformationW(IntPtr server, int id, int kind, out IntPtr data, out int bytes);
        [DllImport("wtsapi32.dll")] static extern void WTSFreeMemory(IntPtr data);
        static string SessionText(int id,int kind) {
            IntPtr data;int bytes;
            if(!WTSQuerySessionInformationW(IntPtr.Zero,id,kind,out data,out bytes)) throw new Win32Exception();
            try {if(bytes<2 || bytes>4096 || (bytes%2)!=0) throw new InvalidOperationException("Windows returned invalid session text.");return Marshal.PtrToStringUni(data) ?? "";}
            finally {WTSFreeMemory(data);}
        }
        public static Session[] ActiveSessions() {
            IntPtr data; int count;
            if (!WTSEnumerateSessionsW(IntPtr.Zero,0,1,out data,out count)) throw new Win32Exception();
            var result=new List<Session>();
            try {
                if(count<0 || count>256) throw new InvalidOperationException("Session inventory exceeds its bound.");
                int size=Marshal.SizeOf(typeof(WtsSession));
                for(int i=0;i<count;i++) {
                    var entry=(WtsSession)Marshal.PtrToStructure(IntPtr.Add(data,i*size),typeof(WtsSession));
                    if(entry.State!=0 || entry.Id<1) continue;
                    IntPtr info; int bytes;
                    if(!WTSQuerySessionInformationW(IntPtr.Zero,entry.Id,24,out info,out bytes)) throw new Win32Exception();
                    try {
                        if(bytes<Marshal.SizeOf(typeof(WtsInfo))) throw new InvalidOperationException("Windows returned incomplete session information.");
                        var value=(WtsInfo)Marshal.PtrToStructure(info,typeof(WtsInfo));
                        string user=SessionText(entry.Id,5), domain=SessionText(entry.Id,7);
                        if(value.State==0 && value.SessionId==entry.Id && !String.IsNullOrWhiteSpace(user) && value.LogonTime>0)
                            result.Add(new Session { SessionId=entry.Id, Account=String.IsNullOrEmpty(domain)?user:domain+"\\"+user, LogonTime=value.LogonTime });
                    } finally { WTSFreeMemory(info); }
                }
            } finally { WTSFreeMemory(data); }
            return result.ToArray();
        }
        [StructLayout(LayoutKind.Sequential)] struct Defaults { public IntPtr DataType, DevMode; public uint Access; }
        [DllImport("winspool.drv",CharSet=CharSet.Unicode,SetLastError=true)] static extern bool OpenPrinterW(string name,out IntPtr printer,ref Defaults defaults);
        [DllImport("winspool.drv",SetLastError=true)] static extern bool ClosePrinter(IntPtr printer);
        [DllImport("winspool.drv",CharSet=CharSet.Unicode,SetLastError=true)] static extern bool GetPrinterW(IntPtr printer,uint level,IntPtr data,uint size,out uint needed);
        [DllImport("winspool.drv",CharSet=CharSet.Unicode,SetLastError=true)] static extern bool SetPrinterW(IntPtr printer,uint level,IntPtr data,uint command);
        [DllImport("winspool.drv",CharSet=CharSet.Unicode,SetLastError=true)] static extern int DocumentPropertiesW(IntPtr window,IntPtr printer,string name,IntPtr output,IntPtr input,uint mode);
        static IntPtr Open(string name) { var defaults=new Defaults { Access=8 }; IntPtr handle; if(!OpenPrinterW(name,out handle,ref defaults)) throw new Win32Exception(); return handle; }
        static byte[] CopyDevMode(IntPtr ptr) {
            if(ptr==IntPtr.Zero) return null;
            int size=(ushort)Marshal.ReadInt16(ptr,68)+(ushort)Marshal.ReadInt16(ptr,70);
            if(size<72 || size>65536) throw new InvalidOperationException("Driver preferences exceed their supported bound.");
            byte[] result=new byte[size]; Marshal.Copy(ptr,result,0,size); return result;
        }
        public static byte[] ReadUserDevMode(string name) {
            IntPtr printer=Open(name);
            try {
                foreach(uint level in new uint[] {9,8}) {
                    uint needed; GetPrinterW(printer,level,IntPtr.Zero,0,out needed);
                    if(needed<IntPtr.Size || needed>1048576) throw new InvalidOperationException("Windows returned invalid preference data.");
                    IntPtr data=Marshal.AllocHGlobal((int)needed);
                    try { if(!GetPrinterW(printer,level,data,needed,out needed)) throw new Win32Exception(); byte[] value=CopyDevMode(Marshal.ReadIntPtr(data)); if(value!=null) return value; }
                    finally { Marshal.FreeHGlobal(data); }
                }
                throw new InvalidOperationException("No user or printer default preferences are available.");
            } finally { ClosePrinter(printer); }
        }
        public static byte[] ValidateDevMode(string name,byte[] input) {
            if(input==null || input.Length<72 || input.Length>65536) throw new ArgumentException("Invalid driver preferences.");
            IntPtr printer=Open(name), src=IntPtr.Zero, dst=IntPtr.Zero;
            try {
                int size=DocumentPropertiesW(IntPtr.Zero,printer,name,IntPtr.Zero,IntPtr.Zero,0);
                if(size<72 || size>65536) throw new InvalidOperationException("The driver cannot validate bounded preferences.");
                src=Marshal.AllocHGlobal(input.Length); Marshal.Copy(input,0,src,input.Length); dst=Marshal.AllocHGlobal(size);
                if(DocumentPropertiesW(IntPtr.Zero,printer,name,dst,src,10)!=1) throw new InvalidOperationException("The driver rejected the requested preferences.");
                return CopyDevMode(dst);
            } finally { if(src!=IntPtr.Zero) Marshal.FreeHGlobal(src); if(dst!=IntPtr.Zero) Marshal.FreeHGlobal(dst); ClosePrinter(printer); }
        }
        public static void SaveUserDevMode(string name,byte[] value) {
            if(value==null || value.Length<72 || value.Length>65536) throw new ArgumentException("Invalid driver preferences.");
            IntPtr printer=Open(name), dev=IntPtr.Zero, info=IntPtr.Zero;
            try {
                dev=Marshal.AllocHGlobal(value.Length); Marshal.Copy(value,0,dev,value.Length); info=Marshal.AllocHGlobal(IntPtr.Size); Marshal.WriteIntPtr(info,dev);
                if(!SetPrinterW(printer,9,info,0)) throw new Win32Exception();
            } finally { if(info!=IntPtr.Zero) Marshal.FreeHGlobal(info); if(dev!=IntPtr.Zero) Marshal.FreeHGlobal(dev); ClosePrinter(printer); }
        }
        [StructLayout(LayoutKind.Sequential,CharSet=CharSet.Unicode)] struct DocInfo { public int Size; public string Name, Output, DataType; public uint Type; }
        [DllImport("gdi32.dll",CharSet=CharSet.Unicode,SetLastError=true)] static extern IntPtr CreateDCW(string driver,string device,string output,IntPtr devmode);
        [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);
        [DllImport("gdi32.dll",CharSet=CharSet.Unicode)] static extern int StartDocW(IntPtr dc,ref DocInfo info);
        [DllImport("gdi32.dll")] static extern int StartPage(IntPtr dc);
        [DllImport("gdi32.dll")] static extern int EndPage(IntPtr dc);
        [DllImport("gdi32.dll")] static extern int EndDoc(IntPtr dc);
        [DllImport("gdi32.dll")] static extern int AbortDoc(IntPtr dc);
        [DllImport("gdi32.dll")] static extern int GetDeviceCaps(IntPtr dc,int index);
        [DllImport("gdi32.dll",CharSet=CharSet.Unicode)] static extern bool TextOutW(IntPtr dc,int x,int y,string text,int count);
        [DllImport("gdi32.dll",CharSet=CharSet.Unicode)] static extern IntPtr CreateFontW(int height,int width,int escapement,int orientation,int weight,uint italic,uint underline,uint strike,uint charset,uint outPrecision,uint clipPrecision,uint quality,uint pitch,string face);
        [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc,IntPtr item);
        [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr item);
        public static int PrintTestDocument(string name,byte[] devmode,string[] lines) {
            if(devmode==null || devmode.Length<72 || devmode.Length>65536 || lines==null || lines.Length>12) throw new ArgumentException("Invalid test document.");
            IntPtr data=Marshal.AllocHGlobal(devmode.Length), dc=IntPtr.Zero, font=IntPtr.Zero, previous=IntPtr.Zero; bool started=false;
            try {
                Marshal.Copy(devmode,0,data,devmode.Length);
                // A test submits one copy without changing the stored user preferences.
                if(devmode.Length<88) throw new ArgumentException("Incomplete printer DEVMODE.");
                Marshal.WriteInt16(data,86,1); Marshal.WriteInt32(data,72,Marshal.ReadInt32(data,72)|0x100);
                dc=CreateDCW("WINSPOOL",name,null,data);
                if(dc==IntPtr.Zero) throw new Win32Exception();
                var info=new DocInfo { Size=Marshal.SizeOf(typeof(DocInfo)), Name="Support Tools - User Test Page" };
                int job=StartDocW(dc,ref info); if(job<=0) throw new InvalidOperationException("Windows did not accept the test document."); started=true;
                if(StartPage(dc)<=0) throw new InvalidOperationException("Windows could not start the test page.");
                int dpi=GetDeviceCaps(dc,90); if(dpi<72 || dpi>10000) throw new InvalidOperationException("Invalid printer resolution.");
                font=CreateFontW(-Math.Max(12,dpi/6),0,0,0,400,0,0,0,1,0,0,0,0,"Arial");
                if(font==IntPtr.Zero) throw new InvalidOperationException("The test-page font could not be created."); previous=SelectObject(dc,font);
                int y=dpi/2;
                foreach(string line in lines) { if(line==null || line.Length>300 || !TextOutW(dc,dpi/2,y,line,line.Length)) throw new InvalidOperationException("The test page could not be rendered."); y+=dpi/3; }
                if(EndPage(dc)<=0 || EndDoc(dc)<=0) throw new InvalidOperationException("Test-page submission could not be confirmed."); started=false; return job;
            } finally { if(started && dc!=IntPtr.Zero) AbortDoc(dc); if(previous!=IntPtr.Zero && dc!=IntPtr.Zero) SelectObject(dc,previous); if(font!=IntPtr.Zero) DeleteObject(font); if(dc!=IntPtr.Zero) DeleteDC(dc); Marshal.FreeHGlobal(data); }
        }
    }
}
