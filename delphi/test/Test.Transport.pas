unit Test.Transport;

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TTransportTests = class
  public
    [Test] procedure MemPairTextRoundTrip;
    [Test] procedure MemPairBinaryRoundTrip;
    [Test] procedure MemPairIsBidirectional;
    [Test] procedure RecvOnEmptyInboxTimesOut;
    [Test] procedure ClosedPeerDeliversThenClosed;
    [Test] procedure SendAfterCloseFails;
    [Test] procedure LocalBrainUrlIsValid;
    [Test] procedure NonLoopbackUrlIsRejected;
    [Test] procedure WrongSchemeOrPathIsRejected;
  end;

implementation

uses
  System.SysUtils, System.Classes, Freefall.Transport;

procedure TTransportTests.MemPairTextRoundTrip;
var
  A, B: IFFTransport;
  Inc: TFFIncoming;
  Err: string;
  Res: TFFRecvResult;
begin
  FFMakeMemPair(A, B);
  Assert.IsTrue(A.SendText('hello', Err));
  Res := B.Recv(0, Inc, Err);
  Assert.IsTrue(Res = rrIncoming);
  Assert.IsTrue(Inc.Kind = ikText);
  Assert.AreEqual('hello', Inc.Text);
end;

procedure TTransportTests.MemPairBinaryRoundTrip;
var
  A, B: IFFTransport;
  Inc: TFFIncoming;
  Err: string;
  Res: TFFRecvResult;
  Payload: TBytes;
begin
  SetLength(Payload, 3);
  Payload[0] := $DE;
  Payload[1] := $AD;
  Payload[2] := $BE;
  FFMakeMemPair(A, B);
  Assert.IsTrue(A.SendBinary(Payload, Err));
  Res := B.Recv(0, Inc, Err);
  Assert.IsTrue(Res = rrIncoming);
  Assert.IsTrue(Inc.Kind = ikBinary);
  Assert.IsTrue(Length(Inc.Bytes) = 3);
  Assert.AreEqual($DE, Integer(Inc.Bytes[0]));
  Assert.AreEqual($BE, Integer(Inc.Bytes[2]));
end;

procedure TTransportTests.MemPairIsBidirectional;
var
  A, B: IFFTransport;
  Inc: TFFIncoming;
  Err: string;
  Res: TFFRecvResult;
begin
  FFMakeMemPair(A, B);
  Assert.IsTrue(B.SendText('back', Err));
  Res := A.Recv(0, Inc, Err);
  Assert.IsTrue(Res = rrIncoming);
  Assert.AreEqual('back', Inc.Text);
end;

procedure TTransportTests.RecvOnEmptyInboxTimesOut;
var
  A, B: IFFTransport;
  Inc: TFFIncoming;
  Err: string;
  Res: TFFRecvResult;
begin
  FFMakeMemPair(A, B);
  Res := B.Recv(0, Inc, Err);
  Assert.IsTrue(Res = rrTimeout);
end;

procedure TTransportTests.ClosedPeerDeliversThenClosed;
var
  A, B: IFFTransport;
  Inc: TFFIncoming;
  Err: string;
  Res: TFFRecvResult;
begin
  FFMakeMemPair(A, B);
  Assert.IsTrue(A.SendText('x', Err));
  A.Close;
  Res := B.Recv(0, Inc, Err);
  Assert.IsTrue(Res = rrIncoming);
  Assert.AreEqual('x', Inc.Text);
  Res := B.Recv(0, Inc, Err);
  Assert.IsTrue(Res = rrIncoming);
  Assert.IsTrue(Inc.Kind = ikClosed);
end;

procedure TTransportTests.SendAfterCloseFails;
var
  A, B: IFFTransport;
  Err: string;
begin
  FFMakeMemPair(A, B);
  A.Close;
  Assert.IsFalse(A.SendText('nope', Err));
  Assert.IsTrue(Err <> '');
end;

procedure TTransportTests.LocalBrainUrlIsValid;
var
  Err: string;
begin
  Assert.IsTrue(FFCheckBrainUrl('ws://127.0.0.1/v1/session', Err));
  Assert.IsTrue(FFCheckBrainUrl('ws://localhost/v1/session', Err));
  Assert.IsTrue(FFCheckBrainUrl('ws://[::1]:8765/v1/session', Err));
end;

procedure TTransportTests.NonLoopbackUrlIsRejected;
var
  Err: string;
begin
  Assert.IsFalse(FFCheckBrainUrl('ws://example.com/v1/session', Err));
  Assert.IsTrue(Err <> '');
  Assert.IsFalse(FFCheckBrainUrl('ws://8.8.8.8/v1/session', Err));
  Assert.IsTrue(Err <> '');
end;

procedure TTransportTests.WrongSchemeOrPathIsRejected;
var
  Err: string;
begin
  Assert.IsFalse(FFCheckBrainUrl('http://127.0.0.1/v1/session', Err));
  Assert.IsTrue(Err <> '');
  Assert.IsFalse(FFCheckBrainUrl('ws://127.0.0.1/nope', Err));
  Assert.IsTrue(Err <> '');
  Assert.IsFalse(FFCheckBrainUrl('ws://127.0.0.1', Err));
  Assert.IsTrue(Err <> '');
end;

end.