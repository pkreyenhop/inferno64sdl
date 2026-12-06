Httpget: module
{
	PATH: con "/dis/lib/httpget.dis";

	Resp: adt {
		code: int;
		status: string;
		ctype: string;
		final_url: string;
		body: array of byte;
	};

	init: fn();
	get: fn(url: string, headers: list of (string, string), maxbytes: int): (ref Resp, string);
	get_file: fn(url, outpath: string, headers: list of (string, string), maxbytes: int): (int, string);
	post: fn(url: string, headers: list of (string, string), body: array of byte, maxbytes: int): (ref Resp, string);
};
