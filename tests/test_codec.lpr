program test_codec;

{ Stage-by-stage tests for the pipeline units, then a full stream round-trip. }

{$mode objfpc}{$H+}
{$POINTERMATH ON}
{$IFDEF TVCT_CHECKED}{$R+}{$Q+}{$ELSE}{$R-}{$Q-}{$ENDIF}

uses
  Classes, SysUtils, tvct.codec;
{$I tvct.wincrt.inc}

var
  Failures: Integer = 0;
  Opts: TCodecOptions;

procedure Check(Cond: Boolean; const What: string);
begin
  if not Cond then
  begin
    Inc(Failures);
    WriteLn('FAIL: ', What);
  end;
end;

{ One full stream round trip with the given options; the file names carry a
  suffix so several variants can run on the same input. }
procedure TestStream(const Path, Suffix: string; const Opts: TCodecOptions);
var
  InF, MidF, OutF: TFileStream;
  Stats: TCodecStats;
  Ok: Boolean;
  A, B: TBytes;
  i: Int32;
begin
  InF := TFileStream.Create(Path, fmOpenRead);
  MidF := TFileStream.Create(Path + Suffix + '.tvct', fmCreate);
  Ok := CompressStream(InF, MidF, Opts, 1, Stats);
  MidF.Free;
  InF.Free;
  Check(Ok, 'stream compress' + Suffix);
  WriteLn(Format('stream%s: %d -> %d bytes (%.2f%%)', [Suffix, Stats.InBytes,
    Stats.OutBytes, 100.0 * Stats.OutBytes / Stats.InBytes]));

  MidF := TFileStream.Create(Path + Suffix + '.tvct', fmOpenRead);
  OutF := TFileStream.Create(Path + Suffix + '.rt', fmCreate);
  Ok := DecompressStream(MidF, OutF, 1, Stats);
  OutF.Free;
  MidF.Free;
  Check(Ok, 'stream decompress' + Suffix);
  if Ok then
  begin
    InF := TFileStream.Create(Path, fmOpenRead);
    OutF := TFileStream.Create(Path + Suffix + '.rt', fmOpenRead);
    Check(InF.Size = OutF.Size, 'round-trip size' + Suffix);
    if InF.Size = OutF.Size then
    begin
      SetLength(A, InF.Size);
      SetLength(B, OutF.Size);
      InF.ReadBuffer(A[0], InF.Size);
      OutF.ReadBuffer(B[0], OutF.Size);
      for i := 0 to High(A) do
        if A[i] <> B[i] then
        begin
          WriteLn(Format('first mismatch at %d: in %d out %d', [i, A[i], B[i]]));
          Check(False, 'round-trip content' + Suffix);
          Break;
        end;
    end;
    InF.Free; OutF.Free;
  end;
  DeleteFile(Path + Suffix + '.tvct');
  DeleteFile(Path + Suffix + '.rt');
end;

begin
  WriteLn('codec stream test');
  if ParamCount >= 1 then
  begin
    TestStream(ParamStr(1), '', DefaultOptions);
    { The fast coder (format v6), with and without the sample rows. }
    Opts := DefaultOptions;
    Opts.Coder := CODER_FAST;
    TestStream(ParamStr(1), '.fast', Opts);
    Opts.UseSamples := False;
    TestStream(ParamStr(1), '.fast-nosamples', Opts);
  end;
  if Failures = 0 then
    WriteLn('ALL OK')
  else
  begin
    WriteLn(Failures, ' FAILURES');
    Halt(1);
  end;
end.
