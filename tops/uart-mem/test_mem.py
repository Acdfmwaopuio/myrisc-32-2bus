import serial, time
s = serial.Serial('/dev/ttyUSB1', 115200, timeout=0.3)
def rd(n):
    b=b''; t=time.time()
    while len(b)<n and time.time()-t<1.0: b+=s.read(n-len(b))
    return b
def frame(op,addr=0,data=0):
    b=[op,addr&255,(addr>>8)&255,(addr>>16)&255,(addr>>24)&255,
         data&255,(data>>8)&255,(data>>16)&255,(data>>24)&255]
    return bytes(b+[sum(b)&255])
def xfer(op,addr=0,data=0):
    s.reset_input_buffer(); s.write(frame(op,addr,data))
    r=rd(6)
    if len(r)!=6: return ('无响应/超时', r.hex())
    st,d,ck=r[0],int.from_bytes(r[1:5],'little'),r[5]
    return dict(status=hex(st), data=hex(d),
                sum='ok' if sum(r[:5])&255==ck else 'SUM-BAD')
print('PING', xfer(0x00))
print('SB  ', xfer(0x20, 0x0100, 0xA5))
print('LB  ', xfer(0x10, 0x0100))
print('LB  ', xfer(0x10, 0x0101))   # 邻居必须是 0
