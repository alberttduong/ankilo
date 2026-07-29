const std = @import("std");
const yazap = @import("yazap");

const Io = std.Io;
const ArrayList = std.ArrayList;

const flashcards = @import("flashcards");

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

pub fn main(init: std.process.Init) !void {
    const arena: std.mem.Allocator = init.arena.allocator();
    const io = init.io;

    var app = yazap.App.init(arena, "fc", "flashcard cli");
    defer app.deinit();

    var cli = app.rootCommand();
    cli.setProperty(.help_on_empty_args);

    try cli.addArg(yazap.Arg.positional("FILE", null, null));
    try cli.addArg(yazap.Arg.booleanOption("version", 'v', "show version"));
    try cli.addArg(yazap.Arg.singleValueOption("topic", 't', "topic to study"));

    const matches = try app.parseProcess(io, init.minimal.args);

    if (matches.containsArg("version")) {
        std.debug.print("v0.1.0\n", .{});
        return;
    }

    const cwd = std.Io.Dir.cwd();
    var file = try cwd.openFile(io, matches.getSingleValue("FILE").?, .{ .mode = .read_only });
    defer file.close(io);

    var buf: [8]u8 = undefined;
    var file_reader = file.reader(io, &buf);
    const reader = &file_reader.interface;



    var cards: ArrayList(Flashcard) = .empty;
    var flashcard_sets: ArrayList(FlashcardSet) = .empty;

    const buf_size = 64;
    var front: Str = Str{};
    var cur_line: [buf_size]u8 = undefined;
    var cur_len: u8 = 0;

    var topic_level: u8 = 0; // non-zero if the line is a header (starting with #)
    // var topics: ArrayList(Str) = .empty;
    var topics: [2]Str = .{Str{}, Str{}};
    var num_topics: u8 = 0; // topics the card is in 0..n

    while (true) {
        var chars: [8]u8 = undefined;
        const n = try reader.readSliceShort(&chars);
        if (n == 0) { break; }

        for (0..n) |i| {
            const c = chars[i];

            if (c == '\n' or c == '-' or c == '#') {
                if (c == '-') {
                    front.init(cur_line, cur_len);
                }

                if (c == '\n') {
                    if (front.len > 0) {
                        var back: Str = Str{};
                        back.init(cur_line, cur_len);
                        const f = Flashcard{.front=front, .back=back};
                        try cards.append(arena, f);
                        
                        if (num_topics == 0) {
                            //try addCard(arena, &flashcard_sets, Str{}, f);
                        }
                        for (0..num_topics) |t| {
                            try addCard(arena, &flashcard_sets, topics[t], f);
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
            } else {
                // todo check 64
                cur_line[cur_len] = c;
                cur_len += 1;
            }
        }
    }

    var total_cards: usize = 0;
    for (flashcard_sets.items) |f| {
        std.debug.print("{d} cards in {s}\n", .{
            f.cards.items.len,
            f.topic.str()
        });
        total_cards += f.cards.items.len;
    }
    std.debug.print("{d} cards total\n", .{total_cards});



    for (cards.items) |_| {
        //c.println();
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
        random.shuffle(Flashcard, cards.items);
        var cards_reviewed: u8 = 0;
        var passed: u8 = 0;
        var cards_failed: ArrayList(Flashcard) = .empty;

        while (cards_reviewed < cards.items.len) {
            std.debug.print("{s}: ", .{cards.items[cards_reviewed].front.str()});
            _ = try stdin_reader.readSliceShort(&input);

            std.debug.print("{s}: ", .{cards.items[cards_reviewed].back.str()});

            if (try read_input(stdin_reader, &[_]u8{'p', 'f'}) == 'p') {
                passed += 1;
            } else {
                try cards_failed.append(arena, cards.items[cards_reviewed]);
            }
                    
            cards_reviewed += 1;
        }
        std.debug.print("Passed {d}, failed {d}\n", .{passed, cards_reviewed-passed});
        std.debug.print("Study cards failed? ", .{});
        if (try read_input(stdin_reader, &[_]u8{'y'}) == 'y') {
            cards = cards_failed;  
        } else {
            break;
        }
    }






    // Stdout is for the actual output of your application, for example if you
    // are implementing gzip, then only the compressed bytes should be sent to
    // stdout, not any debugging messages.
    var stdout_buffer: [1024]u8 = undefined;
    var stdout_file_writer: Io.File.Writer = .init(.stdout(), io, &stdout_buffer);
    const stdout_writer = &stdout_file_writer.interface;

    try flashcards.printAnotherMessage(stdout_writer);

    try stdout_writer.flush(); // Don't forget to flush!
}
