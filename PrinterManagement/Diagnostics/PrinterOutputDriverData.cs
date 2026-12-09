namespace SupportTools.PrinterOutputDiagnostic {
    using System;
    using System.Collections.Generic;
    using System.Runtime.InteropServices;

    public sealed class DriverValue {
        public string Name, KnownSetting;
        public uint Type, Bytes;
    }
    public sealed class DriverData {
        public string State;
        public uint Error;
        public DriverValue[] Values=new DriverValue[0];
    }
    public static class Reader {
        [StructLayout(LayoutKind.Sequential)] struct Defaults { public IntPtr DataType, DevMode; public uint Access; }
        [StructLayout(LayoutKind.Sequential)] struct Value { public IntPtr Name; public uint NameBytes, Type; public IntPtr Data; public uint DataBytes; }
        [DllImport("winspool.drv",CharSet=CharSet.Unicode,SetLastError=true)] static extern bool OpenPrinterW(string name,out IntPtr handle,ref Defaults defaults);
        [DllImport("winspool.drv")] static extern bool ClosePrinter(IntPtr handle);
        [DllImport("winspool.drv",CharSet=CharSet.Unicode)] static extern uint EnumPrinterDataExW(IntPtr handle,string key,IntPtr data,uint size,out uint needed,out uint count);
        static void Inside(IntPtr start,uint bytes,IntPtr pointer,uint length) {
            long offset=pointer.ToInt64()-start.ToInt64();
            if(offset<0||length>bytes||offset>bytes-length)throw new InvalidOperationException("The driver returned an out-of-bounds metadata pointer.");
        }
        static string KnownSetting(string name,uint type,IntPtr data,uint bytes) {
            if(type!=1||bytes<2||bytes>258||bytes%2!=0||
               (name!="PCOptionalOutputBin"&&name!="SPSOptionalOutputBin"&&name!="AccessoryOutputBins"&&name!="PRINT_AUTO_CONFIG"))return null;
            string text=Marshal.PtrToStringUni(data,(int)bytes/2).TrimEnd('\0');
            // Only declared accessory/autoconfiguration identifiers may leave the process.
            string[] allowed={"None","Disabled","HPMailbox2Bin","HPMailbox3Bin","HPMailbox5Bin","HPMailbox8Bin","HPStackerBin","HPCollatorBin","HPJobSeparatorBin","HPOptionalAlternateBin","HPStandardAlternateBin","HPStandardOutputBin1","OptionalInnerOutputBin","InnerFinisher","StandardFinisher","BookletFinisher","OneBinFinisher","TwoBinFinisher","MailBox","TwoBinFinisherWithMailbox","ENABLED_AUTO_CONFIG_TAKES_PRIORITY","DRIVER_PRE_CONFIG_TAKES_PRIORITY","ENABLED_LIMITED_FEATURES_FROM_DEVICE"};
            foreach(string value in allowed)if(text==value)return text;
            return null;
        }
        public static DriverValue[] Parse(IntPtr buffer,uint bytes,uint count) {
            if(buffer==IntPtr.Zero||bytes>1048576||count>256)throw new InvalidOperationException("Driver metadata exceeds its bound.");
            int size=Marshal.SizeOf(typeof(Value));if((long)size*count>bytes)throw new InvalidOperationException("Driver metadata is incomplete.");
            var values=new List<DriverValue>();
            for(uint i=0;i<count;i++){
                var entry=(Value)Marshal.PtrToStructure(IntPtr.Add(buffer,(int)i*size),typeof(Value));
                if(entry.NameBytes<2||entry.NameBytes>512||entry.NameBytes%2!=0)throw new InvalidOperationException("Driver setting name exceeds its bound.");
                Inside(buffer,bytes,entry.Name,entry.NameBytes);
                if(Marshal.ReadInt16(entry.Name,(int)entry.NameBytes-2)!=0)throw new InvalidOperationException("Driver setting name is not terminated.");
                string name=Marshal.PtrToStringUni(entry.Name,(int)entry.NameBytes/2-1);
                if(name.Length==0||name.IndexOf('\0')>=0)throw new InvalidOperationException("Driver setting name is invalid.");
                foreach(char c in name)if(Char.IsControl(c))throw new InvalidOperationException("Driver setting name is invalid.");
                if(entry.DataBytes>0)Inside(buffer,bytes,entry.Data,entry.DataBytes);
                values.Add(new DriverValue {Name=name,Type=entry.Type,Bytes=entry.DataBytes,KnownSetting=entry.DataBytes>0?KnownSetting(name,entry.Type,entry.Data,entry.DataBytes):null});
            }
            return values.ToArray();
        }
        public static DriverData Read(string name) {
            var result=new DriverData {State="Unavailable"};IntPtr printer=IntPtr.Zero,buffer=IntPtr.Zero;
            try{
                var defaults=new Defaults {Access=8};
                if(!OpenPrinterW(name,out printer,ref defaults)){result.Error=(uint)Marshal.GetLastWin32Error();return result;}
                uint needed,count,error=EnumPrinterDataExW(printer,"PrinterDriverData",IntPtr.Zero,0,out needed,out count);
                if(error!=234&&error!=0){result.Error=error;return result;}
                if(needed==0){result.State="Read";return result;}
                if(needed>1048576||count>256){result.State="ExceedsBound";return result;}
                uint allocated=needed;buffer=Marshal.AllocHGlobal((int)allocated);
                error=EnumPrinterDataExW(printer,"PrinterDriverData",buffer,allocated,out needed,out count);
                if(error!=0){result.Error=error;return result;}
                if(needed>allocated){result.State="Changed";return result;}
                result.Values=Parse(buffer,allocated,count);result.State="Read";return result;
            }catch{result.State="InvalidMetadata";return result;}
            finally{if(buffer!=IntPtr.Zero)Marshal.FreeHGlobal(buffer);if(printer!=IntPtr.Zero)ClosePrinter(printer);}
        }
    }
}
