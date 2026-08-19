const std = @import("std");
const yazap = @import("yazap");
const sqlite = @import("sqlite");
const zigtime = @import("time");
const ankilo = @import("ankilo");
const DEV_MODE = @import("build_options").devmode;

const Io = std.Io;
const ArrayList = std.ArrayList;
var sql_logger: ?FileLogger= null;

pub const std_options = std.Options{
    .logFn = myLogFn,
};

const EditErr = error{
    ParseLine,
    ParseId,
    ParseColumn,
    LastColumnLength,
    CardNotFound,
};

const ConfigErr = error{
    CantFindUsername,
    CantOpenConfig,
    ParseLine,
    UnexpectedField,
    ValueError,
};

fn strip(buf: []const u8) []const u8 {
    var start: usize = 0;
    var end: usize = buf.len;
    while (start < end and buf[start] == ' ') {
        start += 1;
    }
    while (end-1 >= start and buf[end-1] == ' ') {
        end -= 1;
    }
    return buf[start..end]; 
}

fn myLogFn(
    comptime message_level: std.log.Level,
    comptime scope: @TypeOf(.enum_literal),
    comptime format: []const u8,
    args: anytype,
) void {
    if (scope == .sqlite) {
        if (sql_logger) |logger| {
            logger.print(format, args) catch {};
            logger.print("\n", .{}) catch {};
            return;
        }
    }
    std.log.defaultLog(message_level, scope, format, args);
}

const TEXT = [200:0]u8;

const DueDate = struct {
    rdate: TEXT, 
    count: u64
};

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
        while (start < end and buf[start] == ' ') {
            start += 1;
        }
        while (end-1 >= start and buf[end-1] == ' ') {
            end -= 1;
        }
        @memcpy(self.val[0..end-start], buf[start..end]);
        self.len = end-start;
    }
};

const FlashcardSet = struct {
    heading: Str = Str{},
    topic: Str = Str{},
    cards: ArrayList(Flashcard) = .empty,

    fn println(self: *const FlashcardSet) void {
        std.debug.print("Set: '{s}' '{s}' {d} cards\n", .{
            self.heading.str(),
            self.topic.str(),
            self.cards.items.len
        });
    }
    
    fn hasHeading(self: FlashcardSet, s: Str) bool {
        return self.heading.eq(s);
    }

    fn hasTopic(self: FlashcardSet, s: Str) bool {
        return self.topic.eq(s);
    }
};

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

const FileLogger= struct {
    writer: *Io.Writer,

    fn print(self: *const FileLogger, comptime s: []const u8, p: anytype) !void {
        try self.writer.print(s, p);
        try self.writer.flush();
    }
};

fn debug_stmt(err: sqlite.DynamicStatement.PrepareError, diags: sqlite.Diagnostics) sqlite.DynamicStatement.PrepareError {
    std.debug.print("error preparing statement: {}\ndiags: {s}\n", .{ err, diags.err.?.message });
    return err;
}

const SM2Card = struct {
    id: u64 = 0,
    file_name: []const u8 = "",
    heading: []const u8 = "",
    topic: []const u8 = "",
    front: []const u8 = "",
    back: []const u8 = "",

    fn println(self: *const SM2Card) void {
        std.debug.print("{s}:{s}\n", .{self.front, self.back});
    }

    fn vprintln(self: *const SM2Card) void {
        std.debug.print("{d} {s} {s} {s} {s}\n", .{
            self.id, self.front, self.back, self.heading, self.topic
        });
    }
};

const Flashcard = struct {
    front: Str = Str{},
    back: Str = Str{},
    id: u64 = 0,
    heading: Str = Str{},
    topic: Str = Str{},
    file_name: Str = Str{},

    fn fromSM2(c: SM2Card) Flashcard {
        return Flashcard{
            .front=Str.fromBuf(c.front),
            .back=Str.fromBuf(c.back),
            .id=c.id,
            .heading=Str.fromBuf(c.heading),
            .file_name=Str.fromBuf(c.file_name),
            .topic=Str.fromBuf(c.topic),
        };
    }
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

fn homepath(arena: std.mem.Allocator, subpath: []const u8) ![:0]const u8 {
    const pwd = std.c.getpwuid(std.os.linux.getuid()) orelse { return ConfigErr.CantFindUsername; };
    const username = pwd.name orelse { return ConfigErr.CantFindUsername; };

    //var path_buf: [64:0]u8 = undefined;
    return try std.fmt.allocPrintSentinel(arena, "/home/{s}/{s}", .{username, subpath}, 0);
}

fn openAnkiloDir(io: Io, arena: std.mem.Allocator, dir_name: []const u8) !std.Io.Dir {
    if (DEV_MODE) {
        return std.Io.Dir.cwd();
    }

    const path = try homepath(arena, dir_name);
    var dir = try std.Io.Dir.openDirAbsolute(io, path, .{});
    return try dir.createDirPathOpen(io, "ankilo", .{});
}

const FCApp = struct {
    io: Io,
    db: *sqlite.Db,
    arena: std.mem.Allocator,
    diags: sqlite.Diagnostics = sqlite.Diagnostics{},
    cardsets: ArrayList(FlashcardSet) = .empty,
    stdin_reader: *Io.Reader,
    o: FileLogger,
    // config
    new_cards_per_day: u64 = 0,

    fn readConfig(self: *FCApp) !void {
        const dir = try openAnkiloDir(self.io, self.arena, ".config");

        var file = dir.createFile(self.io, "ankilo.conf", .{.read=true, .truncate=false}) catch return ConfigErr.CantOpenConfig;

        defer file.close(self.io);

        var buf: [512]u8 = undefined;
        var file_reader = file.reader(self.io, &buf);
        var reader = &file_reader.interface;

        while (true) {
            const line = reader.takeSentinel('\n') catch |err| {
                if (err == error.EndOfStream) {
                    break;
                }
                return err;
            };

            var line_reader = Io.Reader.fixed(line); 
            const field = line_reader.takeSentinel('=') catch return ConfigErr.ParseLine;

            var b: [64]u8 = undefined;
            const b_read = line_reader.readSliceShort(&b) catch return ConfigErr.ParseLine;
            const val = b[0..b_read];

            if (std.mem.eql(u8, field, "new_cards_per_day")) {
                self.new_cards_per_day = std.fmt.parseInt(u64, val, 10) catch return ConfigErr.ValueError;
            } else {
                return ConfigErr.UnexpectedField;
            }
        }
    }

    fn numNewCards(self: *FCApp) !usize {
        const q = "SELECT COUNT(*) FROM flashcards WHERE review_date IS NULL";
        var s = self.db.prepareWithDiags(q, .{ .diags = &self.diags }) catch |err| {
            return debug_stmt(err, self.diags);
        };
        defer s.deinit();
        return try s.oneAlloc(usize, self.arena, .{}, .{}) orelse 0;
    }

    fn doneReviewingNewCard(self: *FCApp, review_date: ?TEXT) !void {
        if (review_date != null) {
            return;
        }
        const q = 
            \\UPDATE user_info
            \\SET new_cards_left_today = new_cards_left_today - 1
            \\WHERE new_cards_left_today > 0
            ;
        var s = self.db.prepareWithDiags(q, .{ .diags = &self.diags }) catch |err| {
            return debug_stmt(err, self.diags);
        };
        defer s.deinit();
        try s.exec(.{}, .{});
    }

    fn numReviewCards(self: *FCApp) !usize {
        const q = "SELECT COUNT(*) FROM flashcards WHERE review_date IS NOT NULL";
        var s = self.db.prepareWithDiags(q, .{ .diags = &self.diags }) catch |err| {
            return debug_stmt(err, self.diags);
        };
        defer s.deinit();
        return try s.oneAlloc(usize, self.arena, .{}, .{}) orelse 0;
    }

    fn setupUserInfoDB(self: *FCApp) !void {
        const createq = 
            \\CREATE TABLE IF NOT EXISTS user_info(
            \\id integer PRIMARY KEY,
            \\last_autom_added_cards TEXT DEFAULT (date('now', 'localtime')),
            \\new_cards_left_today integer DEFAULT 0
            \\)
        ;
        var creates = self.db.prepareWithDiags(createq, .{ .diags = &self.diags }) catch |err| {
            return debug_stmt(err, self.diags);
        };
        defer creates.deinit();
        try creates.exec(.{}, .{});


        const insertq = "INSERT OR IGNORE INTO user_info (id) VALUES (1)";
        var inserts = self.db.prepareWithDiags(insertq, .{ .diags = &self.diags }) catch |err| {
            return debug_stmt(err, self.diags);
        };
        defer inserts.deinit();
        try inserts.exec(.{}, .{});
    }

    fn numNewCardsDueToday(self: *FCApp) !u64 {
        if (self.new_cards_per_day == 0) {
            return 0;
        }
        const sq = 
            \\SELECT new_cards_left_today FROM user_info
            \\WHERE last_autom_added_cards == date('now', 'localtime')
            ;
        var ss = self.db.prepareWithDiags(sq, .{ .diags = &self.diags }) catch |err| {
            return debug_stmt(err, self.diags);
        };
        defer ss.deinit();
        const row = try ss.oneAlloc(u64, self.arena, .{}, .{});
        if (row) |num| {
            return num; 
        }

        const uq = 
            \\UPDATE user_info SET 
            \\  last_autom_added_cards = date('now', 'localtime'),
            \\  new_cards_left_today = ?
            \\WHERE last_autom_added_cards < date('now', 'localtime')
            ;
        var uqs = self.db.prepareWithDiags(uq, .{ .diags = &self.diags }) catch |err| {
            return debug_stmt(err, self.diags);
        };
        defer uqs.deinit();
        try uqs.exec(.{}, .{self.new_cards_per_day});

        return self.new_cards_per_day;
    }

    fn getCardsDue(self: *FCApp) ![]SM2Card {
        const q =
            \\SELECT id, file_name, heading, topic, front, back FROM flashcards
            \\WHERE review_date <= date('now', 'localtime')
            \\UNION
            \\SELECT * FROM (
            \\ SELECT id, file_name, heading, topic, front, back FROM flashcards
            \\ WHERE review_date IS NULL
            \\ LIMIT ?
            \\)
        ;
        var s = self.db.prepareWithDiags(q, .{ .diags = &self.diags }) catch |err| {
            return debug_stmt(err, self.diags);
        };
        defer s.deinit();

        return try s.all(SM2Card, self.arena, .{}, .{
            try self.numNewCardsDueToday()
        });
    }

    fn getCardsDueAndLater(self: *FCApp) ![]DueDate {
        const q = 
            \\SELECT review_date as rdate, COUNT(*) as count 
            \\FROM flashcards
            \\WHERE rdate IS NOT NULL
            \\GROUP BY date(rdate)
            \\ORDER BY date(rdate) ASC
            //LIMIT 20
        ; 
        var s = self.db.prepareWithDiags(q, .{ .diags = &self.diags }) catch |err| {
            return debug_stmt(err, self.diags);
        };
        defer s.deinit();

        return try s.all(DueDate, self.arena, .{}, .{});
    }

    const SetSearch = struct {
        heading: ?Str = null,
        topic: ?Str = null,
    };

    fn findSetI(self: *FCApp, search: SetSearch) !usize {
        for (0..self.cardsets.items.len) |i| {
            const c = self.cardsets.items[i];
            if (search.heading) |h| {
                if (!c.heading.eq(h)) continue;
            }
            if (search.topic) |t| {
                if (!c.topic.eq(t)) continue;
            }

            return i;
        }

        try self.cardsets.append(self.arena, 
            FlashcardSet{
                .heading=search.heading orelse Str{},
                .topic=search.topic orelse Str{},
            }
        );
        return self.cardsets.items.len-1;
    }
    
    fn findSet(self: *FCApp, search: SetSearch) !*FlashcardSet {
        const i = try self.findSetI(search);
        return &self.cardsets.items[i];
    }

    fn addCardTo(self: *FCApp, search: SetSearch, card: Flashcard) !void {
        var set = try self.findSet(search);
        try set.cards.append(self.arena, card);
    }

    fn read_input(self: *FCApp, expected: []const u8) !u8 {
        var input: [1]u8 = undefined;
        while (true) {
            _ = try self.stdin_reader.readSliceShort(&input);

            for (expected) |c| {
                if (input[0] == c) {
                    _ = try self.stdin_reader.discardDelimiterInclusive('\n');
                    return c;
                }
            }
            try self.o.print("expected [{s}], try again: ", .{expected});
            _ = try self.stdin_reader.discardDelimiterInclusive('\n');
        }
        return 0;
    }

    fn make_edit_file(self: *FCApp) !void {
        const q =
            \\SELECT id, file_name, heading, topic, front, back FROM flashcards
        ;
        var s = self.db.prepareWithDiags(q, .{ .diags = &self.diags}) catch |err| {
            return debug_stmt(err, self.diags);
        };
        defer s.deinit();

        const cards = try s.all(SM2Card, self.arena, .{}, .{});

        try self.o.print("- columns: [- or x or /] id front back heading topic\n", .{});
        try self.o.print("- replace first character (-) with (x) to delete\n", .{});
        try self.o.print("- replace first character (-) with (/) to edit\n", .{});
        try self.o.print("- unmodified cards can be removed from the file (optional)\n", .{});
        for (cards) |c| {
            try self.o.print("- {d} - {s} - {s} - {s} - {s}\n", .{
                c.id, c.front, c.back, c.heading, c.topic
            });
        }
    }

    // columns: action id front back heading topic
    fn parse_edit_line(_: *FCApp, buf: []const u8) !?Flashcard {
        var reader = Io.Reader.fixed(buf); 
        var card = Flashcard{};
        const action_bytes = try reader.takeSentinel(' ');
        if (action_bytes.len != 1) {
            return EditErr.ParseLine;
        }
        switch (action_bytes[0]) {
            '/' => {},
            'x' => {},
            '-' => { return null; },
            else => {
                return EditErr.ParseLine;
            }
        }

        const id_bytes = reader.takeSentinel('-') catch return EditErr.ParseId;
        card.id = std.fmt.parseInt(u64, strip(id_bytes), 10) catch return EditErr.ParseId;

        if (action_bytes[0] == 'x') {
            return card;
        }

        var col_bytes = reader.takeSentinel('-') catch return EditErr.ParseColumn ;
        card.front = Str.fromBuf(strip(col_bytes));

        col_bytes = reader.takeSentinel('-') catch return EditErr.ParseColumn;
        card.back = Str.fromBuf(strip(col_bytes));

        col_bytes = reader.takeSentinel('-') catch return EditErr.ParseColumn;
        card.heading = Str.fromBuf(strip(col_bytes));

        var b: [64]u8 = undefined;
        const b_read = reader.readSliceShort(&b) catch return EditErr.ParseColumn;
        if (b_read > 63) return EditErr.LastColumnLength;
        card.topic = Str.fromBuf(strip(b[0..b_read]));

        return card;
    }

    fn parse_edit_file(self: *FCApp, file_name: []const u8) !ArrayList(Flashcard) {
        var file = try Io.Dir.cwd().openFile(self.io, file_name, .{ .mode = .read_only });
        defer file.close(self.io);

        var edits: ArrayList(Flashcard) = .empty;

        var buf: [512]u8 = undefined;
        var file_reader = file.reader(self.io, &buf);
        var reader = &file_reader.interface;
        
        while (true) {
            const line = reader.takeSentinel('\n') catch |err| {
                if (err == error.EndOfStream) {
                    break;
                }
                return err;
            };

            if (try self.parse_edit_line(line)) |edit| {
                try edits.append(self.arena, edit);
            }
        }
        return edits;
    }

    fn review_edits(self: *FCApp, edits: ArrayList(Flashcard)) !void {
        try self.o.print("Review the following edits:\n", .{});

        const q = 
            \\SELECT id, front, back, heading, topic FROM flashcards
            \\WHERE id = ?
            ;
        const Card = struct {
            id: u64,
            front: []const u8,
            back: []const u8,
            heading: []const u8,
            topic: []const u8,
        };
        var s = self.db.prepareWithDiags(q, .{ .diags = &self.diags }) catch |err| {
            return debug_stmt(err, self.diags);
        };
        defer s.deinit();

        var deleted_cards: ArrayList(Card) = .empty;

        for (edits.items) |e| {
            const card = try s.oneAlloc(Card, self.arena, .{}, .{.id=e.id});
            s.reset();

            if (card) |c| {
                if (e.front.len == 0) {
                    try deleted_cards.append(self.arena, c);
                } else {
                    try self.o.print("EDI {d}\n", .{e.id});
                        
                    try self.printChange("front", c.front, e.front);
                    try self.printChange("back", c.back, e.back);
                    try self.printChange("heading", c.heading, e.heading);
                    try self.printChange("topic", c.topic, e.topic);
                }
            } else {
                try self.o.print("Id not found: {d}\n", .{e.id});
                return EditErr.CardNotFound;
            }
        }

        if (deleted_cards.items.len > 0) {
            for (deleted_cards.items) |d| {
                try self.o.print("DEL {d} - {s} - {s} (front/back)\n", .{d.id, d.front, d.back});
            }
        }
    }

    fn printChange(self: *FCApp, title: []const u8, b: []const u8, s: Str) !void {
        if (s.eqArr(b)) {
            return;
        }
        try self.o.print(" - {s} -> {s} ({s})\n", .{b, s.str(), title});
    }

    fn db_update_edits(self: *FCApp, edits: ArrayList(Flashcard)) !void {
        const q =
            \\UPDATE flashcards
            \\SET front=?, back=?, heading=?, topic=?
            \\WHERE id=?
        ;
        var upd_s = self.db.prepareWithDiags(q, .{ .diags = &self.diags }) catch |err| {
            return debug_stmt(err, self.diags);
        };
        defer upd_s.deinit();

        const dq = "DELETE FROM flashcards WHERE id=?";
        var del_s = self.db.prepareWithDiags(dq, .{ .diags = &self.diags }) catch |err| {
            return debug_stmt(err, self.diags);
        };
        defer del_s.deinit();

        for (edits.items) |e| {
            if (e.front.len == 0) {
                try del_s.exec(.{}, .{.id=e.id});
                del_s.reset();
            } else {
                try upd_s.exec(.{}, .{
                    .front=e.front.str(),
                    .back=e.back.str(),
                    .heading=e.heading.str(),
                    .topic=e.topic.str(),
                    .id=e.id,
                });
                upd_s.reset();
            }
        }

        try self.o.print("Successfully updated SM2 cards\n", .{});
    }
};

pub fn main(init: std.process.Init) !void {
    const arena: std.mem.Allocator = init.arena.allocator();
    const io = init.io;

    var stdout_buffer: [1024]u8 = undefined;
    var stdout_file_writer: Io.File.Writer = .init(.stdout(), io, &stdout_buffer);
    var o = FileLogger{.writer=&stdout_file_writer.interface};

    var input: [2]u8 = undefined;
    var stdin = Io.File.stdin().reader(io, &input);
    const stdin_reader = &stdin.interface;

    var app = yazap.App.init(arena, "ankilo", "spaced repetition flashcard cli");
    defer app.deinit();

    const local_share_dir = try openAnkiloDir(io, arena, ".local/share");

    const db_file_name = if (DEV_MODE) "db.db"
        else try homepath(arena, ".local/share/ankilo/db.db");

    var db = try sqlite.Db.init(.{
        .mode = sqlite.Db.Mode{ .File = db_file_name},
        .open_flags = .{
            .write = true,
            .create = true,
        },
    });

    var sql_log_file = try local_share_dir.createFile(io, "error.log", .{});
    defer sql_log_file.close(io);
    var sql_buf: [1024]u8 = undefined;
    var sql_writer: Io.File.Writer = .init(sql_log_file, io, &sql_buf);
    sql_logger = FileLogger{.writer=&sql_writer.interface};

    var fc_app= FCApp{
        .io=io, .db=&db, .arena=arena,
        .stdin_reader=stdin_reader,
        .o=o,
    };
    try fc_app.readConfig();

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
        \\review_date TEXT DEFAULT (date('now', 'localtime')),
        \\CONSTRAINT unique_card_per_topic UNIQUE (topic, front)
        \\)
    ;
    var diags = sqlite.Diagnostics{};
    var stmt = db.prepareWithDiags(create_table_q, .{ .diags = &diags }) catch |err| {
        return debug_stmt(err, diags);
    };
    defer stmt.deinit();
    try stmt.exec(.{}, .{});

    try fc_app.setupUserInfoDB();

    const insert_query =
        \\INSERT INTO flashcards(file_name, heading, topic, front, back, review_date)
        \\VALUES(?, ?, ?, ?, ?, ?)
    ;
    var insert_stmt= db.prepareWithDiags(insert_query, .{ .diags = &diags }) catch |err| {
        return debug_stmt(err, diags);
    };
    defer insert_stmt.deinit();


    const SM2_Params = struct{
        previous_interval: u64,
        repetitions: u64,
        previous_ease: f64,
        review_date: ?TEXT,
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

    try cli.addArgs(&[_]yazap.Arg{
        yazap.Arg.booleanOption("version", 'v', "show version"),
        yazap.Arg.booleanOption("list", 'l', "list cards scheduled to review"),
        yazap.Arg.singleValueOption("upload", 'u', "upload flashcards to SM-2"),
        yazap.Arg.singleValueOption("study", 's', "study the flashcards in a file without uploading"),
        yazap.Arg.singleValueOption("heading", null, "filter cards to study by heading"),
        yazap.Arg.singleValueOption("topic", null, "filter cards to study by topic"),
        yazap.Arg.booleanOption("reverse", 'r', "reverse card fronts and backs"),
        yazap.Arg.booleanOption("preview", null, "preview all cards to study"),
        yazap.Arg.booleanOption("edit", null, "print SM-2 editfile to stdout"),
        yazap.Arg.singleValueOption("upload-edit", null, "upload editfile to update SM2 cards"),
    });

    const matches = try app.parseProcess(io, init.minimal.args);

    if (matches.containsArg("version")) {
        try o.print("v0.1.0\n", .{});
        return;
    }

    if (matches.containsArg("list")) {
        if (fc_app.new_cards_per_day > 0) {
            try o.print("You have {d} new cards due today\n", .{
                try fc_app.numNewCardsDueToday()
            });
            try o.print("{d} new cards remaining ({d}/day) to add to {d} cards in review\n", .{
                try fc_app.numNewCards(), 
                fc_app.new_cards_per_day,
                try fc_app.numReviewCards()
            });
            try o.print("-- Cards to review (not including new ones):\n", .{});
        }
        const cards = try fc_app.getCardsDueAndLater();
        for (cards) |c| {
            try o.print("{d} cards due {s}\n", .{
                c.count, 
                c.rdate[5..10]
            });
        }

        return;
    }

    if (matches.containsArg("edit")) {
        try fc_app.make_edit_file();
        return;
    }

    if (matches.getSingleValue("upload-edit")) |filename| {
        const edits = try fc_app.parse_edit_file(filename);
        try fc_app.review_edits(edits);
        try o.print("Enter y to continue: ", .{});

        const inp = try fc_app.read_input(&[_]u8{'y', 'n'});
        if (inp == 'n') {
            return;
        }

        try fc_app.db_update_edits(edits);
        return;
    }

    if (matches.containsArg("upload") and matches.containsArg("study")) {
        try o.print("upload and study are mutually exclusive options\n", .{});
        return;
    }

    const file_name: []const u8 = matches.getSingleValue("upload") 
        orelse matches.getSingleValue("study") 
        orelse "";

    var cards: ArrayList(Flashcard) = .empty;

    const buf_size = 64;
    var front: Str = Str{};
    var cur_line: [buf_size]u8 = undefined;
    var cur_len: u8 = 0;

    var topic_level: u8 = 0; // non-zero if the line is a header (starting with #)
    // var topics: ArrayList(Str) = .empty;
    var topics: [2]Str = .{Str{}, Str{}};
    var num_topics: u8 = 0; // topics the card is in 0..n

    const UploadInfo = struct {
        skips: u64 = 0,
        updates: u64 = 0,
        inserts: u64 = 0,
        fails: u64 = 0,
    };
    var upload_info = UploadInfo{}; //todo

    // either...
    // -u Uploading cards to database
    // -s Reading cards from file to study
    if (matches.containsArg("upload") or matches.containsArg("study")) {
        const cwd = Io.Dir.cwd();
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
                        const f = Flashcard{
                            .front=front, 
                            .back=back,
                        };

                        try fc_app.addCardTo(.{}, f);

                        if (num_topics > 1) {
                            try fc_app.addCardTo(.{
                                .heading=topics[0],
                                .topic=topics[1]
                            }, f);
                        } else if (num_topics > 0) {
                            try fc_app.addCardTo(.{
                                .heading=topics[0],
                            }, f);
                        }

                        const topic = if (num_topics > 1) topics[1].str() else "";
                        if (matches.containsArg("upload")) {
                            upload_info.inserts += 1;
                            insert_stmt.reset();
                            insert_stmt.exec(.{}, .{
                                .file_name=file_name,
                                .heading=if (num_topics > 0) topics[0].str() else "",
                                .topic=topic,
                                .front=front.str(),
                                .back=back.str(),
                                .review_date=null,
                            }) catch |err| {
                                upload_info.inserts -= 1;
                                switch (err) {
                                    error.SQLiteConstraint => {
                                        try o.print("- didn't add duplicate card: {s} - {s} (front/topic)\n", .{front.str(), topic});
                                        upload_info.skips += 1;
                                    },
                                    else => {
                                        upload_info.fails += 1;
                                        return debug_stmt(err, diags);
                                    }
                                }
                            };
                        }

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
        try o.print("Finished uploading cards\n", .{});
        try o.print("Inserted {d}, Skipped {d} duplicates\n", .{
            upload_info.inserts,
            upload_info.skips,
        });
        return;
    }

    // study a file
    // or sm2
    // or preview

    try o.print(
        \\-- Review Instructions:
        \\Enter 'j' to reveal the back of the card or 'q' to quit.
        \\After revealing, enter your score from 0-5.
        \\0-2 if you got it wrong and 3-5 if you got it right.
        \\
        \\
    , .{});

    var sm2mode = !matches.containsArg("study");
    if (sm2mode) {
        try o.print("Studying with sm-2\n", .{});

        const res = try fc_app.getCardsDue();

        var fcards: ArrayList(Flashcard) = .empty;
        for (res) |c| {
            try fcards.append(arena, Flashcard.fromSM2(c));
        }
        cards = fcards;
    }

    if (matches.getSingleValue("topic")) |t| {
        const s = try fc_app.findSet(.{.topic=Str.fromBuf(t)});
        cards = s.cards;
    } else if (matches.getSingleValue("heading")) |h| {
        const s = try fc_app.findSet(.{.heading=Str.fromBuf(h)});
        cards = s.cards;
    } else if (fc_app.cardsets.items.len > 0) {
        cards = fc_app.cardsets.items[0].cards;
    }

    try o.print("Studying {d} cards", .{ cards.items.len });
    if (matches.getSingleValue("topic")) |t| {
        try o.print(" from topic {s}\n", .{ t });
    } else if (matches.getSingleValue("heading")) |h| {
        try o.print(" from heading {s}\n", .{ h });
    } else {
        try o.print("\n", .{ });
    }

    var random_source : std.Random.IoSource = .{ .io = io };
    const random = random_source.interface();

    if (matches.containsArg("preview")) {
        for (cards.items) |c| {
            try o.print("{s} | {s}\n", .{c.front.str(), c.back.str()});
        }
        return;
    }

    while (true) {
        random.shuffle(Flashcard, cards.items);
        var cards_reviewed: u8 = 0;
        var passed: u8 = 0;
        var cards_failed: ArrayList(Flashcard) = .empty;

        while (cards_reviewed < cards.items.len) {
            const card = cards.items[cards_reviewed];

            const front_txt, const back_txt = 
                if (matches.containsArg("reverse")) 
                    .{card.back, card.front}
                else
                    .{card.front, card.back}; 

            try o.print("{s}: ", .{front_txt.str()});
            var inp = try fc_app.read_input(&[_]u8{'j', 'q'});
            if (inp == 'q') {
                break;
            }

            try o.print("{s}: ", .{back_txt.str()});

            inp = try fc_app.read_input(&[_]u8{'0','1','2','3','4','5'});
            cards_reviewed += 1;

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
                    //try o.print("prev: {d}, {d}, {d}\nsm2: {any}\n", .{ p.repetitions, p.previous_interval, p.previous_ease, r });

                    var dt = zigtime.DateTime.nowAtOffset(-28); // pdt
                    dt = dt.addDays(r.interval);

                    //try o.print("{s}-{s}\n", .{ dt.toISOString()[5..7], dt.toISOString()[8..10]});
                    try fc_app.doneReviewingNewCard(p.review_date);
                    
                    update_stmt.reset();
                    try update_stmt.exec(.{}, .{
                        .previous_interval=r.interval,
                        .repetitions=r.repetitions,
                        .previous_ease=r.ease,
                        .review_date=dt.toISOString()[0..10],
                        .id=card.id}
                    );
                }
            }
        }
        try o.print("Passed {d}, failed {d}\n", .{passed, cards_reviewed-passed});
        if (cards_reviewed-passed == 0) {
            break;
        }

        try o.print("Study cards failed? ", .{});
        if (try fc_app.read_input(&[_]u8{'y', 'n'}) == 'y') {
            cards = cards_failed;  
            sm2mode = false;
        } else {
            break;
        }
    }
}
