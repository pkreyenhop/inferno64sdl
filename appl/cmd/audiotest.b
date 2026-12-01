implement AudioTest;

include "sys.m";
include "draw.m";

sys: Sys;
AudioTest: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

Rate: con 8000;
Frames: con 400;
Seconds: con 2;
Period: con 20;                  # 400 Hz square wave at 8 kHz
Amplitude: con 12000;

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	if (len argv > 1) {
		sys->fprint(sys->fildes(2), "usage: audiotest\n");
		raise "fail:usage";
	}

	ctl := sys->open("#A/audioctl", Sys->OWRITE);
	if (ctl == nil) {
		sys->fprint(sys->fildes(2), "audiotest: cannot open #A/audioctl: %r\n");
		raise "fail:audioctl";
	}
	format := array of byte "rate 8000\nbits 16\nchans 2\nenc pcm";
	if (sys->write(ctl, format, len format) < 0) {
		sys->fprint(sys->fildes(2), "audiotest: cannot configure audio: %r\n");
		raise "fail:configure";
	}

	out := sys->open("#A/audio", Sys->OWRITE);
	if (out == nil) {
		sys->fprint(sys->fildes(2), "audiotest: cannot open #A/audio: %r\n");
		raise "fail:audio";
	}

	sys->print("Playing a 400 Hz test tone for %d seconds...\n", Seconds);
	buf := array[Frames * 4] of byte;
	for (block := 0; block < Rate * Seconds / Frames; block++) {
		for (frame := 0; frame < Frames; frame++) {
			pos := block * Frames + frame;
			sample := Amplitude;
			if (pos % Period >= Period / 2)
				sample = -Amplitude;
			lo := byte (sample & 16rFF);
			hi := byte ((sample >> 8) & 16rFF);
			i := frame * 4;
			buf[i] = lo;
			buf[i+1] = hi;
			buf[i+2] = lo;
			buf[i+3] = hi;
		}
		n := sys->write(out, buf, len buf);
		if (n != len buf) {
			sys->fprint(sys->fildes(2), "audiotest: audio write failed: %r\n");
			raise "fail:write";
		}
	}
	sys->print("Audio test finished.\n");
}
