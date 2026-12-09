namespace SupportTools.PrinterUser {
    using System;
    using System.Collections.Generic;
    using System.Diagnostics;
    using System.Net;
    using System.Net.Sockets;
    using System.Security.Cryptography;
    using System.Text;
    using System.Threading;

    public sealed class PhysicalOutput { public int Index; public string Name; }
    public sealed class OutputInventory {
        public string State="Unknown", Reason="Unavailable", Identity="";
        public int DeviceIndex;
        public PhysicalOutput[] Outputs=new PhysicalOutput[0];
    }
    public sealed class SnmpValue { public long[] Oid; public byte Tag; public byte[] Data; }
    public static class OutputSnmp {
        static int sequence;
        static readonly long[] names=Oid("1.3.6.1.2.1.43.9.2.1.7");
        static byte[] Join(params byte[][] items) { var result=new List<byte>();foreach(var item in items)result.AddRange(item);return result.ToArray(); }
        static byte[] Tlv(byte tag,byte[] value) {
            if(value.Length>65500)throw new ArgumentException("SNMP value exceeds its bound.");
            var prefix=new List<byte>();prefix.Add(tag);
            if(value.Length<128)prefix.Add((byte)value.Length);
            else if(value.Length<256){prefix.Add(0x81);prefix.Add((byte)value.Length);}
            else{prefix.Add(0x82);prefix.Add((byte)(value.Length>>8));prefix.Add((byte)value.Length);}
            prefix.AddRange(value);return prefix.ToArray();
        }
        static byte[] Integer(int value) {
            byte[] data=BitConverter.GetBytes(value);Array.Reverse(data);int offset=0;
            while(offset<3 && ((data[offset]==0 && (data[offset+1]&128)==0)||(data[offset]==255 && (data[offset+1]&128)!=0)))offset++;
            byte[] result=new byte[4-offset];Array.Copy(data,offset,result,0,result.Length);return Tlv(2,result);
        }
        public static long[] Oid(string text) {
            var parts=text.TrimStart('.').Split('.');if(parts.Length<2||parts.Length>64)throw new ArgumentException("Invalid SNMP OID.");
            long[] result=new long[parts.Length];for(int i=0;i<parts.Length;i++)if(!Int64.TryParse(parts[i],out result[i])||result[i]<0||result[i]>UInt32.MaxValue)throw new ArgumentException("Invalid SNMP OID.");
            if(result[0]>2||(result[0]<2&&result[1]>39))throw new ArgumentException("Invalid SNMP OID.");return result;
        }
        static void SubIdentifier(List<byte> bytes,long value) {
            byte[] buffer=new byte[5];int n=0;do{buffer[n++]=(byte)(value&127);value>>=7;}while(value>0);
            for(int i=n-1;i>=0;i--)bytes.Add((byte)(buffer[i]|(i>0?128:0)));
        }
        static byte[] EncodeOid(long[] oid) {var bytes=new List<byte>();SubIdentifier(bytes,oid[0]*40+oid[1]);for(int i=2;i<oid.Length;i++)SubIdentifier(bytes,oid[i]);return Tlv(6,bytes.ToArray());}
        static long[] DecodeOid(byte[] data) {
            var values=new List<long>();long value=0;int bytes=0;
            foreach(byte b in data){value=(value<<7)+(b&127);if(++bytes>5||value>UInt32.MaxValue+80L)throw new InvalidOperationException("Invalid SNMP OID.");if((b&128)==0){values.Add(value);value=0;bytes=0;}}
            if(bytes!=0||values.Count<1||values.Count>63)throw new InvalidOperationException("Invalid SNMP OID.");
            long first=values[0];values.RemoveAt(0);values.Insert(0,first<40?first:first<80?first-40:first-80);values.Insert(0,first<40?0:first<80?1:2);return values.ToArray();
        }
        sealed class Reader {
            readonly byte[] bytes;int position;
            public Reader(byte[] data){bytes=data;}
            public byte[] Read(byte expected){byte tag;byte[] value=Read(out tag);if(tag!=expected)throw new InvalidOperationException("Invalid SNMP response type.");return value;}
            public byte[] Read(out byte tag){
                if(position+2>bytes.Length)throw new InvalidOperationException("Incomplete SNMP response.");tag=bytes[position++];int length=bytes[position++];
                if((length&128)!=0){int count=length&127;if(count<1||count>2||position+count>bytes.Length)throw new InvalidOperationException("Invalid SNMP length.");length=0;for(int i=0;i<count;i++)length=(length<<8)|bytes[position++];}
                if(length>65500||position+length>bytes.Length)throw new InvalidOperationException("Incomplete SNMP response.");byte[] result=new byte[length];Array.Copy(bytes,position,result,0,length);position+=length;return result;
            }
            public int Number(){byte[] data=Read(2);if(data.Length<1||data.Length>4)throw new InvalidOperationException("Invalid SNMP number.");int result=(data[0]&128)==0?0:-1;foreach(byte b in data)result=unchecked((result<<8)|b);return result;}
            public void End(){if(position!=bytes.Length)throw new InvalidOperationException("Unexpected SNMP response data.");}
        }
        public static byte[] Request(int id,string community,string oid,bool next) {
            byte[] secret=Encoding.UTF8.GetBytes(community??"");if(secret.Length<1||secret.Length>255)throw new ArgumentException("Invalid configured SNMP community.");
            byte[] binding=Tlv(0x30,Join(EncodeOid(Oid(oid)),Tlv(5,new byte[0])));
            byte[] pdu=Tlv(next?(byte)0xA1:(byte)0xA0,Join(Integer(id),Integer(0),Integer(0),Tlv(0x30,binding)));
            return Tlv(0x30,Join(Integer(0),Tlv(4,secret),pdu));
        }
        public static SnmpValue Response(byte[] packet,int id,string community) {
            if(packet==null||packet.Length<2||packet.Length>65507)throw new InvalidOperationException("Invalid SNMP packet.");
            var envelope=new Reader(packet);var message=new Reader(envelope.Read(0x30));envelope.End();
            if(message.Number()!=0)throw new InvalidOperationException("Unexpected SNMP version.");
            byte[] received=message.Read(4),expected=Encoding.UTF8.GetBytes(community??"");if(received.Length!=expected.Length)throw new InvalidOperationException("Mismatched SNMP response.");
            int difference=0;for(int i=0;i<received.Length;i++)difference|=received[i]^expected[i];if(difference!=0)throw new InvalidOperationException("Mismatched SNMP response.");
            var pdu=new Reader(message.Read(0xA2));message.End();if(pdu.Number()!=id)throw new InvalidOperationException("Mismatched SNMP request ID.");
            int status=pdu.Number(),index=pdu.Number();if(status!=0||index!=0)throw new InvalidOperationException("The configured SNMP view did not provide the requested data.");
            var list=new Reader(pdu.Read(0x30));pdu.End();var binding=new Reader(list.Read(0x30));list.End();
            long[] oid=DecodeOid(binding.Read(6));byte tag;byte[] data=binding.Read(out tag);binding.End();return new SnmpValue {Oid=oid,Tag=tag,Data=data};
        }
        static string Text(SnmpValue value) {
            if(value.Tag!=4||value.Data.Length>255)throw new InvalidOperationException("Invalid output name.");
            string result=new UTF8Encoding(false,true).GetString(value.Data).TrimEnd('\0').Trim();foreach(char c in result)if(Char.IsControl(c))throw new InvalidOperationException("Invalid output name.");return result;
        }
        static string OidText(long[] oid){return String.Join(".",Array.ConvertAll(oid,v=>v.ToString(System.Globalization.CultureInfo.InvariantCulture)));}
        static int Compare(long[] a,long[] b){for(int i=0;i<Math.Min(a.Length,b.Length);i++)if(a[i]!=b[i])return a[i]<b[i]?-1:1;return a.Length.CompareTo(b.Length);}
        static bool Child(long[] root,long[] value){if(value.Length<=root.Length)return false;for(int i=0;i<root.Length;i++)if(value[i]!=root[i])return false;return true;}
        static SnmpValue Exchange(UdpClient socket,Stopwatch watch,int total,string community,string oid,bool next) {
            int remaining=total-(int)watch.ElapsedMilliseconds;if(remaining<1)throw new TimeoutException();
            int id=Interlocked.Increment(ref sequence)&Int32.MaxValue;byte[] request=Request(id,community,oid,next);
            socket.Client.ReceiveTimeout=Math.Min(900,remaining);socket.Send(request,request.Length);var peer=new IPEndPoint(IPAddress.Any,0);
            return Response(socket.Receive(ref peer),id,community);
        }
        public static OutputInventory Read(string address,string community,int deviceIndex,int port,int timeoutMs) {
            var result=new OutputInventory();IPAddress ip;
            if(!IPAddress.TryParse(address,out ip)||String.IsNullOrEmpty(community)||Encoding.UTF8.GetByteCount(community)>255||deviceIndex<0||port<1||port>65535||timeoutMs<100||timeoutMs>10000){result.Reason="InvalidConfiguration";return result;}
            IPAddress unicast=ip.IsIPv4MappedToIPv6?ip.MapToIPv4():ip;
            if(ip.IsIPv6Multicast||unicast.Equals(IPAddress.Any)||unicast.Equals(IPAddress.IPv6Any)||unicast.Equals(IPAddress.Broadcast)||(unicast.AddressFamily==AddressFamily.InterNetwork&&unicast.GetAddressBytes()[0]>=224)){result.Reason="InvalidConfiguration";return result;}
            try {
                using(var socket=new UdpClient(ip.AddressFamily)){
                    socket.Connect(new IPEndPoint(ip,port));var watch=Stopwatch.StartNew();var entries=new List<Tuple<int,int,string>>();long[] previous=names;bool complete=false;
                    for(int n=0;n<65;n++){
                        var value=Exchange(socket,watch,timeoutMs,community,OidText(previous),true);
                        if(Compare(value.Oid,previous)<=0)throw new InvalidOperationException("SNMP walk did not advance.");
                        if(!Child(names,value.Oid)){complete=true;break;}
                        if(value.Oid.Length!=names.Length+2||value.Oid[names.Length]<1||value.Oid[names.Length]>Int32.MaxValue||value.Oid[names.Length+1]<1||value.Oid[names.Length+1]>Int32.MaxValue)throw new InvalidOperationException("Invalid output index.");
                        if(entries.Count==64)throw new InvalidOperationException("Output inventory exceeds its bound.");
                        string name=Text(value);if(String.IsNullOrWhiteSpace(name))throw new InvalidOperationException("An output name is unavailable.");
                        entries.Add(Tuple.Create((int)value.Oid[names.Length],(int)value.Oid[names.Length+1],name));previous=value.Oid;
                    }
                    if(!complete||entries.Count==0){result.Reason="NoCompleteOutputTable";return result;}
                    var indexes=new HashSet<int>();foreach(var entry in entries)indexes.Add(entry.Item1);
                    if(deviceIndex==0){if(indexes.Count!=1){result.Reason="AmbiguousDevice";return result;}foreach(int index in indexes)deviceIndex=index;}
                    if(!indexes.Contains(deviceIndex)){result.Reason="ConfiguredDeviceNotFound";return result;}
                    var outputs=new List<PhysicalOutput>();foreach(var entry in entries)if(entry.Item1==deviceIndex)outputs.Add(new PhysicalOutput {Index=entry.Item2,Name=entry.Item3});
                    result.DeviceIndex=deviceIndex;result.Outputs=outputs.ToArray();result.State="Confirmed";result.Reason="CompletePrinterMibTable";
                    // Identity is optional. Never expose the configured community or a raw serial.
                    try {
                        string serialOid="1.3.6.1.2.1.43.5.1.1.17."+deviceIndex;var serialValue=Exchange(socket,watch,timeoutMs,community,serialOid,false);
                        if(Compare(serialValue.Oid,Oid(serialOid))==0){string serial=Text(serialValue);if(serial.Length>0)using(var hash=SHA256.Create())result.Identity=BitConverter.ToString(hash.ComputeHash(Encoding.UTF8.GetBytes(serial))).Replace("-","");}
                    } catch { }
                    return result;
                }
            }catch(SocketException){result.Reason="CommunicationUnavailable";}catch(TimeoutException){result.Reason="Timeout";}catch{result.Reason="InvalidOrIncompleteResponse";}
            return result;
        }
    }
}
