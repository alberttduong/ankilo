const std = @import("std");
const yazap = @import("yazap");
const sqlite = @import("sqlite");

const Io = std.Io;
const ArrayList = std.ArrayList;

const flashcards = @import("flashcards");

const zigtime = @import("time");

const Str = struct {
    val: [64]u8 = undefined,
    len: usize = 0,

    fn eqArr(self: *const Str, other: []const u8) bool {
        if (self.len != other.len) {
            return false;
        }
        for (0..self.len) |i| {
            if (self.val[i] != other[i]) {
                return false;
            }
        }
        return true;
    }
    fn eq(self: *const Str, other: Str) bool {
        if (self.len != other.len) {
            return false;
        }
        for (0..self.len) |i| {
            if (self.val[i] != other.val[i]) {
                return false;
            }
        }
        return true;
    }
    fn str(self: *const Str) []const u8 {
        return self.val[0..self.len];
    }
    fn println(self: *const Str) void {
        std.debug.print("{s}\n", .{self.str()});
    }
    fn fromBuf(buf: []const u8) Str {
        var buffer: [64]u8 = undefined; 
        @memcpy(buffer[0..buf.len], buf);

        return Str{.val=buffer, .len=buf.len};
    }
    fn init(self: *Str, buf: [64]u8, e: u8) void {
        var start: u8 = 0;
        var end: u8 = e;
        while (start <= end and buf[start] == ' ') {
            start += 1;
        }
        while (end-1 >= start and buf[end-1] == ' ') {
            end -= 1;
        }
        @memcpy(self.val[0..end-start], buf[start..end]);
        self.len = end-start;
    }
};

const Flashcard = struct {
    front: Str,
    back: Str,
    fn printFront(self: *const Flashcard) void {
        std.debug.print("{s}", .{self.front.str()});
    }
    fn printBack(self: *const Flashcard) void {
        std.debug.print("{s}", .{self.back.str()});
    }
    fn println(self: *const Flashcard) void {
        std.debug.print("{s} | {s}\n", .{self.front.str(), self.back.str()});
    }
};

const FlashcardSet = struct {
    topic: Str,
    cards: ArrayList(Flashcard)
};

fn addCard(alloc: std.mem.Allocator, sets: *ArrayList(FlashcardSet), topic: Str, card: Flashcard) !void {
    var set_i: usize = sets.items.len;
    for (0..sets.items.len) |i| {
        if (sets.items[i].topic.eq(topic))  {
            set_i = i;
            break;
        }
    }
    if (set_i == sets.items.len) {
        try sets.append(alloc, FlashcardSet{.topic=topic, .cards=.empty});
    }

    try sets.items[set_i].cards.append(alloc, card);
}

fn read_input(reader: *std.Io.Reader, expected: []const u8) error{ReadFailed}!u8 {
    var input: [2]u8 = undefined;
    while (true) {
        _ = try reader.readSliceShort(&input);
        for (expected) |c| {
            if (input[0] == c) {
                return c;
            }
        }
        std.debug.print("expected [{s}], try again: ", .{expected});
    }
    return 0;
}

fn calc_sm2(quality: u64, repetitions: u64, previous_interval: u64, previous_ease: f64) struct{interval: u64, repetitions: u64, ease: f64} {
    if (quality < 3) {
        return .{.repetitions=0, .interval=1, .ease=previous_ease};
    }
    
    const q: f64 = @floatFromInt(quality);
    return .{
        .interval=switch (repetitions) {
            0 => 1,
            1 => 6,
            else => @ceil(@as(f64, @floatFromInt(previous_interval)) * previous_ease)
        },
        .repetitions=repetitions+1,
        .ease=@max(1.3, previous_ease + (0.1 - (5.0-q) * (0.08 + (5.0-q) * 0.02)))
    };
}

const stdout = struct {
    writer: *Io.Writer,

    fn print(self: *stdout, comptime s: []const u8, p: anytype) !void {
        try self.writer.print(s, p);
        try self.writer.flush();
    }
};

fn debug_stmt(err: sqlite.DynamicStatement.PrepareError, diags: sqlite.Diagnostics) sqlite.DynamicStatement.PrepareError {
    std.debug.print("error preparing statement: {}\ndiags: {s}\n", .{ err, diags.err.?.message });
    return err;
}

const Time = struct {
    years: u64,
    months: u64,
    days: u64,
    hours: u64,
    minutes: u64,
    seconds: u64,
};

fn convertSeconds(total_seconds: u64) Time {
    const sec_in_min: u64 = 60;
    const sec_in_hour: u64 = 60 * sec_in_min;
    const sec_in_day: u64 = 24 * sec_in_hour;
    const sec_in_month: u64 = 30 * sec_in_day; // Approximate 30-day month
    const sec_in_year: u64 = 365 * sec_in_day; // Standard 365-day year

    var rem = total_seconds;

    const years = rem / sec_in_year;
    rem %= sec_in_year;

    const months = rem / sec_in_month;
    rem %= sec_in_month;

    const days = rem / sec_in_day;
    rem %= sec_in_day;

    const hours = rem / sec_in_hour;
    rem %= sec_in_hour;

    const minutes = rem / sec_in_min;
    const seconds = rem % sec_in_min;

    return .{
        .years = years,
        .months = months,
        .days = days,
        .hours = hours,
        .minutes = minutes,
        .seconds = seconds,
    };
}

const SM2Card = struct {
    id: u64 = 0,
    file_name: []const u8 = "",
    heading: []const u8 = "",
    topic: []const u8 = "",
    front: []const u8,
    back: []const u8,

    fn printFront(self: *const Flashcard) void {
        std.debug.print("{s}", .{self.front});
    }
    fn printBack(self: *const Flashcard) void {
        std.debug.print("{s}", .{self.back});
    }
};

fn SM2Cards_to_flashcards(alloc: std.mem.Allocator, cards: []SM2Card) !ArrayList(Flashcard) {
    var res: ArrayList(Flashcard) = .empty;
    for (cards) |c| {
        try res.append(alloc, .{
            .front=Str.fromBuf(c.front), 
            .back=Str.fromBuf(c.back)
        });
    }
    return res;
}

fn isostring_to_datetime(iso_str: [200:0]u8) !zigtime.DateTime {
    const years = try std.fmt.parseInt(u16, iso_str[0..4], 10);
    const months = try std.fmt.parseInt(u16, iso_str[5..7], 10);
    const days = try std.fmt.parseInt(u16, iso_str[8..10], 10);
    if (iso_str[10] == 0) {
        return zigtime.DateTime.init(years, months-1, days-1, 0, 0, 0, 0);
    }

    const hours = try std.fmt.parseInt(u16, iso_str[11..13], 10);
    const minutes = try std.fmt.parseInt(u16, iso_str[14..16], 10);
    const secs = try std.fmt.parseInt(u16, iso_str[17..19], 10);
    return zigtime.DateTime.init(years, months-1, days-1, hours, minutes, secs, 0);
}

fn getCardsDue(io: Io, db: *sqlite.Db, arena: std.mem.Allocator) ![]SM2Card {
    var diags = sqlite.Diagnostics{};
    const q =
        \\SELECT id, file_name, heading, topic, front, back FROM flashcards
        \\WHERE review_date < ? 
    ;
    var s = db.prepareWithDiags(q, .{ .diags = &diags }) catch |err| {
        return debug_stmt(err, diags);
    };
    defer s.deinit();

    const time = std.Io.Timestamp.now(io, std.Io.Clock.real);
    return try s.all(SM2Card, arena, .{}, .{
        zigtime.DateTime.initUnix(@intCast(time.toSeconds())).toISOString()
    });
}

pub fn main(init: std.process.Init) !void {
    const arena: std.mem.Allocator = init.arena.allocator();
    const io = init.io;

    var stdout_buffer: [1024]u8 = undefined;
    var stdout_file_writer: Io.File.Writer = .init(.stdout(), io, &stdout_buffer);
    var o = stdout{.writer=&stdout_file_writer.interface};

    //var errfile = try std.Io.Dir.cwd().createFile(io, "stderr.log", .{});
    //defer errfile.close(io);
    //const posix = std.c;
    //_ = posix.dup2(errfile.handle, posix.STDERR_FILENO);

    var app = yazap.App.init(arena, "fc", "flashcard cli");
    defer app.deinit();

    var db = try sqlite.Db.init(.{
        .mode = sqlite.Db.Mode{ .File = "./db.db" },
        .open_flags = .{
            .write = true,
            .create = true,
        },
    });

    //try db.exec("DROP TABLE IF EXISTS flashcards", .{}, .{});

    const create_table_q = 
        \\CREATE TABLE IF NOT EXISTS flashcards(
        \\id integer PRIMARY KEY, 
        \\file_name text NOT NULL,
        \\heading text,
        \\topic text,
        \\front text NOT NULL,
        \\back text NOT NULL,
        \\repetitions integer DEFAULT 0 NOT NULL,
        \\previous_interval integer DEFAULT 0 NOT NULL,
        \\previous_ease real DEFAULT 2.5 NOT NULL,
        \\review_date TEXT DEFAULT (datetime('now')),
        \\CONSTRAINT unique_card_per_topic UNIQUE (topic, front)
        \\)
    ;

    var diags = sqlite.Diagnostics{};
    var stmt = db.prepareWithDiags(create_table_q, .{ .diags = &diags }) catch |err| {
        return debug_stmt(err, diags);
    };
    defer stmt.deinit();

    try stmt.exec(.{}, .{});


    const insert_query =
        \\INSERT INTO flashcards(file_name, heading, topic, front, back)
        \\VALUES(?, ?, ?, ?, ?)
    ;
    var insert_stmt= db.prepareWithDiags(insert_query, .{ .diags = &diags }) catch |err| {
        return debug_stmt(err, diags);
    };
    defer insert_stmt.deinit();


    const SM2_Params = struct{
        previous_interval: u64,
        repetitions: u64,
        previous_ease: f64,
        review_date: [200:0]u8,
    };
    const update_query =
        \\UPDATE flashcards
        \\SET previous_interval=?, repetitions=?, previous_ease=?, review_date=?
        \\WHERE id=?
    ;
    var update_stmt= db.prepareWithDiags(update_query, .{ .diags = &diags }) catch |err| {
        return debug_stmt(err, diags);
    };
    defer update_stmt.deinit();

    const search_query =
        \\SELECT previous_interval, repetitions, previous_ease, review_date FROM flashcards
        \\WHERE id=?
    ;
    var search_stmt = db.prepareWithDiags(search_query, .{ .diags = &diags }) catch |err| {
        return debug_stmt(err, diags);
    };
    defer search_stmt.deinit();


    var cli = app.rootCommand();

    try cli.addArg(yazap.Arg.booleanOption("version", 'v', "show version"));
    try cli.addArg(yazap.Arg.booleanOption("list", 'l', "list cards due this week"));
    try cli.addArg(yazap.Arg.singleValueOption("upload", 'u', "upload flashcards to db"));
    try cli.addArg(yazap.Arg.singleValueOption("study", 's', "name of file to study"));
    try cli.addArg(yazap.Arg.singleValueOption("heading", 'h', "name of heading to study (# header1)"));
    try cli.addArg(yazap.Arg.singleValueOption("topic", 't', "name of topic to study (## header2)"));

    const matches = try app.parseProcess(io, init.minimal.args);

    if (matches.containsArg("version")) {
        try o.print("v0.1.0\n", .{});
        return;
    }

    if (matches.containsArg("list")) {
        const cards = try getCardsDue(io, &db, arena);
        for (cards) |_| {
            //try o.print("{s}\n", .{r.front});
        }

        try o.print("You have {d} cards to review today\n", .{cards.len});
        return;
    }

    if (matches.containsArg("upload") and matches.containsArg("study")) {
        std.debug.print("upload and study are mutually exclusive options\n", .{});
        return;
    }

    const file_name: []const u8 = matches.getSingleValue("upload") 
        orelse matches.getSingleValue("study") 
        orelse "";

    var cards: ArrayList(SM2Card) = .empty;
    const flashcard_sets: ArrayList(FlashcardSet) = .empty;

    const buf_size = 64;
    var front: Str = Str{};
    var cur_line: [buf_size]u8 = undefined;
    var cur_len: u8 = 0;

    var topic_level: u8 = 0; // non-zero if the line is a header (starting with #)
    // var topics: ArrayList(Str) = .empty;
    var topics: [2]Str = .{Str{}, Str{}};
    var num_topics: u8 = 0; // topics the card is in 0..n

    // either...
    // -u Uploading cards to database
    // -f Reading cards from file to study
    if (matches.containsArg("upload") or matches.containsArg("file")) {
        const cwd = std.Io.Dir.cwd();
        var file = try cwd.openFile(io, file_name, .{ .mode = .read_only });
        defer file.close(io);

        var buf: [8]u8 = undefined;
        var file_reader = file.reader(io, &buf);
        const reader = &file_reader.interface;

        while (true) {
            var chars: [8]u8 = undefined;
            const n = try reader.readSliceShort(&chars);
            if (n == 0) { break; }

            for (0..n) |i| {
                const c = chars[i];

                if (c != '\n' and c != '-' and c != '#') {
                    // todo check 64
                    cur_line[cur_len] = c;
                    cur_len += 1;
                    continue;
                }

                if (c == '-') {
                    front.init(cur_line, cur_len);
                }

                if (c == '\n') {
                    if (front.len > 0) {
                        var back: Str = Str{};
                        back.init(cur_line, cur_len);
                        //const f = Flashcard{.front=front, .back=back};
                        const f = SM2Card{
                            .front=front.str(), 
                            .back=back.str(),
                        };
                        try cards.append(arena, f);
                        
                        for (0..num_topics) |_| {
                            //try addCard(arena, &flashcard_sets, topics[t], f);
                        }

                        insert_stmt.reset();
                        insert_stmt.exec(.{}, .{
                            .file_name=file_name,
                            .heading=if (num_topics > 0) topics[0].str() else "",
                            .topic=if (num_topics > 1) topics[1].str() else "",
                            .front=front.str(),
                            .back=back.str(),
                        }) catch |err| {
                            if (diags.err) |e| {
                                if (e.code != 2067) {
                                    return debug_stmt(err, diags);
                                }
                            }
                            
                        };

                        front = Str{};
                    }
                    if (topic_level > 0) {
                        // todo max num of topics
                        var topic: Str = Str{};
                        topic.init(cur_line, cur_len);
                        topics[topic_level-1] = topic;
                        num_topics = topic_level;
                        topic_level = 0;
                    }
                }

                if (c == '#') {
                    topic_level += 1;
                }

                cur_line = undefined;
                cur_len = 0;
            }
        }
    }
    if (matches.containsArg("upload")) {
        try o.print("finished uploading cards\n", .{});
        return;
    }

    // study a file
    // or sm2

    const sm2mode = !matches.containsArg("study");
    if (sm2mode) {
        try o.print("Studying with sm-2\n", .{});

        const res = try getCardsDue(io, &db, arena);
        for (res) |r| {
            try o.print("{s}\n", .{r.front});
        }

        try cards.appendSlice(arena, res[0..]);
    }

    std.debug.print("{d} cards\n", .{cards.items.len});

    var input: [2]u8 = undefined;
    var stdin = std.Io.File.stdin().reader(io, &input);
    var stdin_reader = &stdin.interface;

    if (matches.getSingleValue("topic")) |t| {
        var found = false;
        for (flashcard_sets.items) |set| {
            if (set.topic.eqArr(t)) {
                cards = set.cards;
                found = true;
                break;
            }
        }

        if (!found) {
            std.debug.print("topic \"{s}\" not found in file\n", .{t});
            return;
        }
    }

    var random_source : std.Random.IoSource = .{ .io = io };
    const random = random_source.interface();

    while (true) {
        random.shuffle(SM2Card, cards.items);
        var cards_reviewed: u8 = 0;
        var passed: u8 = 0;
        var cards_failed: ArrayList(SM2Card) = .empty;

        while (cards_reviewed < cards.items.len) {
            const card = cards.items[cards_reviewed];
            cards_reviewed += 1;

            std.debug.print("{s}: ", .{card.front});
            _ = try stdin_reader.readSliceShort(&input);

            std.debug.print("{s}: ", .{card.back});

            const inp = try read_input(stdin_reader, &[_]u8{'0','1','2','3','4','5'});

            // if card not in database, default values
            //

            switch (inp) {
                '0','1','2' => {
                    try cards_failed.append(arena, card);
                },
                '3','4','5' => {
                    passed += 1;
                },
                else => {
                },
            }

            if (sm2mode) {
                search_stmt.reset();
                const row = try search_stmt.oneAlloc(SM2_Params, arena, .{}, .{.id=card.id});
                if (row) |p| {
                    const r = calc_sm2(inp-'0', p.repetitions, p.previous_interval, p.previous_ease);
                    std.debug.print("{any}\n", .{r});

                    var dt = try isostring_to_datetime(p.review_date);
                    dt = dt.addDays(r.interval);
                    
                    update_stmt.reset();
                    try update_stmt.exec(.{}, .{
                        .previous_interval=r.interval,
                        .repetitions=r.repetitions,
                        .previous_ease=r.ease,
                        .review_date=dt.toISOString(),
                        .id=card.id}
                    );
                }
            }
        }
        std.debug.print("Passed {d}, failed {d}\n", .{passed, cards_reviewed-passed});
        std.debug.print("Study cards failed? ", .{});
        if (try read_input(stdin_reader, &[_]u8{'y', 'n'}) == 'y') {
            cards = cards_failed;  
        } else {
            break;
        }
    }
}
