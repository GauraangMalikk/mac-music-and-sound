-- extract-art.applescript — Playlist Cycle plugin
--
-- Usage: osascript extract-art.applescript <playlist persistent ID> <output prefix>
--
-- Writes the artwork of the first 4 *different* albums in the playlist (in
-- playlist order) to <prefix>1 ... <prefix>4, which is what Music builds its
-- playlist cover from. Prints how many files were written (0-4).
-- Tracks without an album name count as their own "album".

on run argv
	set pid to item 1 of argv
	set outPrefix to item 2 of argv
	set maxScan to 300 -- enough to find 4 albums without walking huge playlists
	set seenAlbums to {}
	set written to 0
	tell application "Music"
		set p to (first playlist whose persistent ID is pid) -- own, Apple Music or Songs
		set n to count of tracks of p
		if n > maxScan then set n to maxScan
		repeat with i from 1 to n
			try
				set t to track i of p
				set albumKey to (album of t) & tab & (album artist of t)
				if (album of t) is "" then set albumKey to "track" & tab & (name of t)
				if albumKey is not in seenAlbums then
					if (count of artworks of t) > 0 then
						set artData to raw data of artwork 1 of t
						set written to written + 1
						my writeBytes(outPrefix & written, artData)
						set end of seenAlbums to albumKey
						if written is 4 then exit repeat
					end if
				end if
			end try
		end repeat
	end tell
	return written as text
end run

on writeBytes(filePath, theData)
	set f to open for access (POSIX file filePath) with write permission
	try
		set eof f to 0
		write theData to f
		close access f
	on error errMsg
		close access f
		error errMsg
	end try
end writeBytes
