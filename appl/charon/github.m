CharonGithub: module
{
	PATH: con "/dis/charon/github.dis";

	init: fn();
	is_github_page: fn(host, path: string): int;
	render: fn(path: string): (array of byte, string);
};
