#include "dat.h"
#include "fns.h"
#include "error.h"
#include "audio.h"

#include <pthread.h>
#include <time.h>

/* Values shared with audio-tbls.c. */
#define Audio_Mic_Val       1
#define Audio_Linein_Val    2
#define Audio_Speaker_Val   1
#define Audio_Headphone_Val 2
#define Audio_Lineout_Val   3
#define Audio_Pcm_Val       1
#define Audio_Ulaw_Val      2
#define Audio_Alaw_Val      3

#include "audio-tbls.c"

#undef malloc
#undef free
#undef realloc
#undef calloc
#include <SDL3/SDL.h>

static Audio_t av;
static SDL_AudioStream *in;
static SDL_AudioStream *out;
static int opened;
static int audio_ready;
static pthread_mutex_t audiolock = PTHREAD_MUTEX_INITIALIZER;

static void
pausems(int ms)
{
	struct timespec ts;
	ts.tv_sec = ms / 1000;
	ts.tv_nsec = (ms % 1000) * 1000000L;
	nanosleep(&ts, nil);
}

static int
audiospec(Audio_d *d, SDL_AudioSpec *s)
{
	if(d->enc != Audio_Pcm_Val || (d->bits != 8 && d->bits != 16)
	|| d->chan < 1 || d->chan > 2 || d->rate == 0)
		return 0;
	s->format = d->bits == 8 ? SDL_AUDIO_U8 : SDL_AUDIO_S16LE;
	s->channels = d->chan;
	s->freq = d->rate;
	return 1;
}

static SDL_AudioStream*
newstream(Audio_d *d, SDL_AudioDeviceID devid)
{
	SDL_AudioSpec spec;
	if(!audiospec(d, &spec))
		return nil;
	return SDL_OpenAudioDeviceStream(devid, &spec, nil, nil);
}

Audio_t*
getaudiodev(void)
{
	return &av;
}

void
audio_file_init(void)
{
	audio_info_init(&av);
	audio_ready = SDL_InitSubSystem(SDL_INIT_AUDIO);
	if(!audio_ready)
		fprint(2, "audio: SDL audio initialization failed: %s\n", SDL_GetError());
}

void
audio_file_open(Chan *c, int omode)
{
	USED(c);
	pthread_mutex_lock(&audiolock);
	if(opened){
		pthread_mutex_unlock(&audiolock);
		error(Einuse);
	}
	if(!audio_ready){
		pthread_mutex_unlock(&audiolock);
		error(Eio);
	}
	if(omode == OREAD || omode == ORDWR){
		in = newstream(&av.in, SDL_AUDIO_DEVICE_DEFAULT_RECORDING);
		if(in == nil){
			fprint(2, "audio: cannot open default recording device: %s\n", SDL_GetError());
			goto fail;
		}
		if(!SDL_ResumeAudioStreamDevice(in))
			goto fail;
	}
	if(omode == OWRITE || omode == ORDWR){
		out = newstream(&av.out, SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK);
		if(out == nil){
			fprint(2, "audio: cannot open default playback device: %s\n", SDL_GetError());
			goto fail;
		}
		if(!SDL_ResumeAudioStreamDevice(out))
			goto fail;
	}
	opened = 1;
	pthread_mutex_unlock(&audiolock);
	return;
fail:
	if(in != nil){
		SDL_DestroyAudioStream(in);
		in = nil;
	}
	if(out != nil){
		SDL_DestroyAudioStream(out);
		out = nil;
	}
	pthread_mutex_unlock(&audiolock);
	error(Eio);
}

void
audio_file_close(Chan *c)
{
	USED(c);
	pthread_mutex_lock(&audiolock);
	if(out != nil){
		SDL_FlushAudioStream(out);
		while(SDL_GetAudioStreamQueued(out) > 0)
			pausems(10);
		SDL_DestroyAudioStream(out);
		out = nil;
	}
	if(in != nil){
		SDL_DestroyAudioStream(in);
		in = nil;
	}
	opened = 0;
	pthread_mutex_unlock(&audiolock);
}

long
audio_file_read(Chan *c, void *va, long count, vlong offset)
{
	long total;
	int n, ba;
	uchar *p;

	USED(c);
	USED(offset);
	pthread_mutex_lock(&audiolock);
	if(in == nil){
		pthread_mutex_unlock(&audiolock);
		error(Eperm);
	}
	ba = (av.in.bits * av.in.chan) / Bits_Per_Byte;
	if(ba <= 0 || count % ba){
		pthread_mutex_unlock(&audiolock);
		error(Ebadarg);
	}
	p = va;
	total = 0;
	while(total < count){
		while((n = SDL_GetAudioStreamAvailable(in)) < ba)
			pausems(10);
		n = SDL_GetAudioStreamData(in, p + total, count - total);
		if(n <= 0){
			pthread_mutex_unlock(&audiolock);
			error(Eio);
		}
		total += n;
	}
	pthread_mutex_unlock(&audiolock);
	return total;
}

long
audio_file_write(Chan *c, void *va, long count, vlong offset)
{
	long total, maxqueued;
	int ba, chunk;
	uchar *p;

	USED(c);
	USED(offset);
	pthread_mutex_lock(&audiolock);
	if(out == nil){
		pthread_mutex_unlock(&audiolock);
		error(Eperm);
	}
	ba = (av.out.bits * av.out.chan) / Bits_Per_Byte;
	if(ba <= 0 || count % ba){
		pthread_mutex_unlock(&audiolock);
		error(Ebadarg);
	}
	maxqueued = av.out.buf * Audio_Max_Buf / Audio_Max_Val;
	if(maxqueued < 1024)
		maxqueued = 1024;
	p = va;
	total = 0;
	while(total < count){
		while(SDL_GetAudioStreamQueued(out) > maxqueued)
			pausems(10);
		chunk = count - total;
		if(chunk > maxqueued)
			chunk = maxqueued;
		chunk -= chunk % ba;
		if(chunk == 0)
			chunk = ba;
		if(!SDL_PutAudioStreamData(out, p + total, chunk)){
			pthread_mutex_unlock(&audiolock);
			error(Eio);
		}
		total += chunk;
	}
	pthread_mutex_unlock(&audiolock);
	return total;
}

long
audio_ctl_write(Chan *c, void *va, long count, vlong offset)
{
	Audio_t next;
	int changein, changeout;

	USED(c);
	USED(offset);
	pthread_mutex_lock(&audiolock);
	next = av;
	next.in.flags = 0;
	next.out.flags = 0;
	if(!audioparse(va, count, &next)){
		pthread_mutex_unlock(&audiolock);
		error(Ebadarg);
	}
	changein = (next.in.flags & AUDIO_MOD_FLAG) != 0;
	changeout = (next.out.flags & AUDIO_MOD_FLAG) != 0;
	next.in.flags = 0;
	next.out.flags = 0;
	if(opened){
		if(changein && in != nil){
			SDL_DestroyAudioStream(in);
			in = nil;
			in = newstream(&next.in, SDL_AUDIO_DEVICE_DEFAULT_RECORDING);
			if(in == nil || !SDL_ResumeAudioStreamDevice(in))
				goto fail;
		}
		if(changeout && out != nil){
			SDL_DestroyAudioStream(out);
			out = nil;
			out = newstream(&next.out, SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK);
			if(out == nil || !SDL_ResumeAudioStreamDevice(out))
				goto fail;
		}
	}
	av = next;
	pthread_mutex_unlock(&audiolock);
	return count;
fail:
	if(in != nil && changein){
		SDL_DestroyAudioStream(in);
		in = nil;
	}
	if(out != nil && changeout){
		SDL_DestroyAudioStream(out);
		out = nil;
	}
	pthread_mutex_unlock(&audiolock);
	error(Ebadarg);
	return count;
}
