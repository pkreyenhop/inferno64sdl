CharonWiki: module
{
	PATH: con "/dis/charon/wiki.dis";

	init: fn();
	is_wiki_page: fn(host, path, query: string): int;
	render: fn(host, path, query: string): (array of byte, string);
};
