use strict;
use warnings;
use utf8;
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use Cwd     qw(abs_path getcwd);
use FindBin qw($Bin);

my $prog = File::Spec->catfile( $Bin, 'deed.pl' );

require_ok($prog) or BAIL_OUT("Could not load $prog");

my $orig_cwd = getcwd();

END {
    chdir $orig_cwd if defined $orig_cwd && -d $orig_cwd;
}

sub p {
    return File::Spec->catfile(@_);
}

sub write_file {
    my ( $path, $content ) = @_;
    open my $fh, '>:raw', $path or die "open($path): $!";
    print {$fh} $content;
    close $fh or die "close($path): $!";
}

sub slurp_file {
    my ($path) = @_;
    open my $fh, '<:raw', $path or die "open($path): $!";
    local $/;
    my $s = <$fh>;
    close $fh or die "close($path): $!";
    return $s;
}

sub names {
    my ($entries) = @_;
    return [ map { $_->name } @$entries ];
}

sub find_index {
    my ( $entries, $name ) = @_;
    for my $i ( 0 .. $#$entries ) {
        return $i if $entries->[$i]->name eq $name;
    }
    return undef;
}

sub set_cursor_to_name {
    my ( $model, $name ) = @_;
    my $i = find_index( $model->entries, $name );
    die "entry not found: $name" unless defined $i;
    $model->{cursor} = $i;
    $model->_fix_scroll;
    return $i;
}

sub new_app {
    my ($cwd) = @_;
    return Deed::App->new( cwd => $cwd );
}

my $tmp      = tempdir( CLEANUP => 1 );
my $root     = abs_path($tmp);
my $dir_a    = p( $root, 'adir' );
my $dir_b    = p( $root, 'bdir' );
my $file_a   = p( $root, 'afile.txt' );
my $file_b   = p( $root, 'bfile.txt' );
my $dest_dir = p( $root, 'dest' );

mkdir $dir_a    or die "mkdir($dir_a): $!";
mkdir $dir_b    or die "mkdir($dir_b): $!";
mkdir $dest_dir or die "mkdir($dest_dir): $!";
write_file( $file_a,                   "alpha\n" );
write_file( $file_b,                   "beta\n" );
write_file( p( $dir_a, 'nested.txt' ), "nested\n" );

subtest 'util helpers' => sub {
    is( Deed::Util::clamp( 5,  1, 10 ), 5,  'clamp keeps value in range' );
    is( Deed::Util::clamp( 0,  1, 10 ), 1,  'clamp raises low value' );
    is( Deed::Util::clamp( 99, 1, 10 ), 10, 'clamp lowers high value' );

    is( Deed::Util::shorten( 'abc', 5 ),
        'abc', 'shorten leaves short string alone' );
    is( Deed::Util::shorten( 'abcdef', 4 ),
        'a...', 'shorten truncates with ascii dots' );
    is( Deed::Util::shorten( 'abcdef', 0 ), '', 'shorten handles zero width' );
    like( Deed::Util::parent_dir($dir_a),
        qr/\Q$root\E\z/, 'parent_dir returns containing directory' );

    is( Deed::Util::basename($file_a),
        'afile.txt', 'basename returns final path component' );
};

subtest 'filesystem listing sorts dirs first then names' => sub {
    my $entries = Deed::FS::list_dir($root);
    my $got     = names($entries);
    is_deeply(
        $got,
        [ '.', '..', 'adir', 'bdir', 'dest', 'afile.txt', 'bfile.txt' ],
        'entries sorted as expected'
    );

    ok( $entries->[0]->is_dir,   'first entry is directory' );
    ok( !$entries->[-1]->is_dir, 'last entry is file' );
};

subtest 'model loads cwd and current entry' => sub {
    my $m = Deed::Model->new( cwd => $root );
    is( $m->cwd,                 $root,  'cwd initialized' );
    is( getcwd(),                $root,  'process cwd follows model cwd' );
    is( $m->cursor,              0,      'cursor starts at 0' );
    is( $m->top,                 0,      'top starts at 0' );
    is( $m->current_entry->name, '.', 'current entry starts at dot entry' );
};

subtest 'up/down movement clamps at edges' => sub {
    my $m = Deed::Model->new( cwd => $root );

    $m->move_up;
    is( $m->cursor, 0, 'move_up at top stays at top' );

    $m->move_down for 1 .. 10;
    is( $m->cursor, $#{ $m->entries }, 'move_down clamps at last row' );

    $m->move_up;
    is( $m->current_entry->name, 'afile.txt', 'move_up from end works' );
};

subtest 'page up and page down adjust cursor and scroll' => sub {
    my $page_root = tempdir( CLEANUP => 1 );
    for my $i ( 1 .. 30 ) {
        write_file( p( $page_root, sprintf( 'file%02d.txt', $i ) ), "$i\n" );
    }

    my $m = Deed::Model->new( cwd => $page_root );
    $m->set_screen_rows(10);

    $m->page_down;
    ok( $m->cursor > 0, 'page_down moves cursor' );
    ok( $m->top > 0,    'page_down advances top' );

    my $after_down = $m->cursor;
    $m->page_up;
    ok( $m->cursor < $after_down, 'page_up moves cursor upward' );
    is( $m->top, 0, 'page_up can return to top' );
};

subtest 'enter_current descends into directory' => sub {
    my $m = Deed::Model->new( cwd => $root );
    set_cursor_to_name( $m, 'adir' );

    my ( $kind, $path ) = $m->enter_current;
    is( $kind,   'dir',  'enter_current reports dir' );
    is( $path,   $dir_a, 'enter_current returns entered dir path' );
    is( $m->cwd, $dir_a, 'cwd changed to child directory' );
    is( $m->current_entry->name, '.', 'child directory starts at dot entry' );
    ok( defined find_index( $m->entries, 'nested.txt' ),
        'child directory listing includes nested file' );
};

subtest 'enter_current returns file for regular file' => sub {
    my $m = Deed::Model->new( cwd => $root );
    set_cursor_to_name( $m, 'afile.txt' );

    my ( $kind, $path ) = $m->enter_current;
    is( $kind,   'file',  'enter_current reports file' );
    is( $path,   $file_a, 'enter_current returns file path' );
    is( $m->cwd, $root,   'cwd unchanged after file enter' );
};

subtest 'goto_parent returns to parent and selects previous child' => sub {
    my $m = Deed::Model->new( cwd => $dir_a );
    is( $m->cwd,  $dir_a, 'starting cwd is child dir' );
    is( getcwd(), $dir_a, 'process cwd follows child dir' );

    $m->goto_parent;
    is( $m->cwd,  $root, 'returned to parent directory' );
    is( getcwd(), $root, 'process cwd returns to parent directory' );
    is( $m->current_entry->name, 'adir', 'cursor lands on former child entry' );
};

subtest 'enter_current updates the process cwd when changing directories' =>
  sub {
    my $m = Deed::Model->new( cwd => $root );
    set_cursor_to_name( $m, 'adir' );

    $m->enter_current;
    is( getcwd(), $dir_a, 'enter_current changes the process cwd' );
  };

subtest 'jump_to_path enters a directory directly' => sub {
    my $m = Deed::Model->new( cwd => $root );

    my ( $kind, $path ) = $m->jump_to_path($dir_b);
    is( $kind, 'dir', 'jump_to_path reports a directory target' );
    is( $path, $dir_b, 'jump_to_path returns the entered directory path' );
    is( $m->cwd, $dir_b, 'jump_to_path changes cwd to the target directory' );
    is( getcwd(), $dir_b, 'process cwd follows jump_to_path for a directory' );
};

subtest 'jump_to_path lands on a file by entering its parent directory' => sub {
    my $m = Deed::Model->new( cwd => $root );

    my ( $kind, $path ) = $m->jump_to_path($file_b);
    is( $kind, 'file', 'jump_to_path reports a file target' );
    is( $path, $file_b, 'jump_to_path returns the requested file path' );
    is( $m->cwd, $root, 'jump_to_path enters the file parent directory' );
    is( getcwd(), $root, 'process cwd follows the file parent directory' );
    is( $m->current_entry->name, 'bfile.txt',
        'jump_to_path selects the requested file entry' );
};

subtest 'jump_back restores a prior directory location' => sub {
    my $m = Deed::Model->new( cwd => $root );
    set_cursor_to_name( $m, 'adir' );
    my $from = $m->location_snapshot;

    $m->enter_current;
    $m->record_jump_location($from);
    my $loc = $m->jump_back;

    ok( defined $loc, 'jump_back returns the restored location' );
    is( $m->cwd, $root, 'jump_back restores the prior directory' );
    is( getcwd(), $root, 'jump_back restores the process cwd' );
    is( $m->current_entry->name, 'adir',
        'jump_back restores the previous selected entry' );
};

subtest 'jump_back restores a prior file selection in the same directory' =>
  sub {
    my $m = Deed::Model->new( cwd => $root );
    set_cursor_to_name( $m, 'afile.txt' );
    my $from = $m->location_snapshot;

    $m->select_search_match('bfile');
    $m->record_jump_location($from);
    $m->jump_back;

    is( $m->cwd, $root, 'jump_back stays in the same directory when needed' );
    is( $m->current_entry->name, 'afile.txt',
        'jump_back restores the previous file selection' );
};

subtest 'jump_back falls back when the saved entry no longer exists' => sub {
    my $jump_root = tempdir( CLEANUP => 1 );
    my $src_dir   = p( $jump_root, 'src' );
    my $other_dir = p( $jump_root, 'other' );
    mkdir $src_dir   or die "mkdir($src_dir): $!";
    mkdir $other_dir or die "mkdir($other_dir): $!";
    write_file( p( $src_dir, 'a.txt' ), 'A' );
    write_file( p( $src_dir, 'b.txt' ), 'B' );
    write_file( p( $other_dir, 'c.txt' ), 'C' );

    my $m = Deed::Model->new( cwd => $src_dir );
    set_cursor_to_name( $m, 'b.txt' );
    my $from = $m->location_snapshot;

    unlink p( $src_dir, 'b.txt' ) or die "unlink(b.txt): $!";
    $m->jump_to_path($other_dir);
    $m->record_jump_location($from);
    $m->jump_back;

    is( $m->cwd, abs_path($src_dir), 'jump_back restores the saved directory' );
    is( $m->current_entry->name, 'a.txt',
        'jump_back falls back to a valid remaining entry' );
};

subtest 'select_search_match uses case-insensitive substring matching' => sub {
    my $m = Deed::Model->new( cwd => $root );

    my $entry = $m->select_search_match('FILE.TXT');
    is( $entry->name, 'afile.txt', 'returns the first substring match' );
    is( $m->current_entry->name,
        'afile.txt', 'cursor moves to the matched entry' );
};

subtest 'read_key maps ctrl-o' => sub {
    my @keys = ("\x0f");

    no warnings qw(redefine once);
    local *Deed::Input::ReadKey = sub { return shift @keys };

    is( Deed::Input::read_key(), 'ctrl-o', 'read_key decodes Ctrl-O' );
};

subtest 'prompt_line cancels immediately on esc' => sub {
    my @keys = ( 'a', 'b', 'esc' );

    no warnings 'redefine';
    local *Deed::Input::read_key = sub { return shift @keys };

    my $output = '';
    open my $stdout, '>', \$output or die "open scalar stdout: $!";
    local *STDOUT = $stdout;

    my $line = Deed::Input::prompt_line('Search');
    ok( !defined $line, 'esc cancels prompt input' );
};

subtest 'prompt_line still returns the default on empty enter' => sub {
    my @keys = ('enter');

    no warnings 'redefine';
    local *Deed::Input::read_key = sub { return shift @keys };

    my $output = '';
    open my $stdout, '>', \$output or die "open scalar stdout: $!";
    local *STDOUT = $stdout;

    is( Deed::Input::prompt_line( 'Rename to', default => $root ),
        $root, 'empty enter keeps default value' );
};

subtest 'prompt_yes_no cancels on esc even after typed input' => sub {
    my @keys = ( 'y', 'esc' );

    no warnings 'redefine';
    local *Deed::Input::read_key = sub { return shift @keys };

    my $output = '';
    open my $stdout, '>', \$output or die "open scalar stdout: $!";
    local *STDOUT = $stdout;

    my $result = Deed::Input::prompt_yes_no('Delete 1 item(s)?');
    ok( !defined $result, 'esc cancels yes/no prompt after typed input' );
};

subtest 'complete_path fills in a unique directory match and keeps slash' =>
  sub {
    my $completion_root = tempdir( CLEANUP => 1 );
    my $target_dir      = p( $completion_root, 'beta' );
    mkdir $target_dir or die "mkdir($target_dir): $!";
    my $saved_cwd = getcwd();

    chdir $completion_root or die "chdir($completion_root): $!";

    is( Deed::Input::complete_path('be'),
        'beta/', 'unique directory completion appends a trailing slash' );

    chdir $saved_cwd or die "chdir($saved_cwd): $!";
  };

subtest 'complete_path extends to the longest shared prefix' => sub {
    my $completion_root = tempdir( CLEANUP => 1 );
    mkdir p( $completion_root, 'alpha' )    or die;
    mkdir p( $completion_root, 'alphabet' ) or die;
    my $saved_cwd = getcwd();

    chdir $completion_root or die "chdir($completion_root): $!";

    is( Deed::Input::complete_path('alp'),
        'alpha', 'multiple matches extend to their shared prefix' );

    chdir $saved_cwd or die "chdir($saved_cwd): $!";
};

subtest 'complete_path falls back to the default when line is empty' => sub {
    my $completion_root = tempdir( CLEANUP => 1 );
    my $target_dir      = p( $completion_root, 'dest' );
    mkdir $target_dir or die "mkdir($target_dir): $!";

    is(
        Deed::Input::complete_path( '', default => p( $completion_root, 'de' ) ),
        p( $completion_root, 'dest' ) . '/',
        'empty line completion can expand from the default path'
    );
};

subtest 'prompt_line uses tab for path completion when enabled' => sub {
    my $completion_root = tempdir( CLEANUP => 1 );
    my $target_dir      = p( $completion_root, 'dest' );
    mkdir $target_dir or die "mkdir($target_dir): $!";
    my $saved_cwd = getcwd();

    my @keys = ( 'd', 'e', 'tab', 'enter' );

    no warnings 'redefine';
    local *Deed::Input::read_key = sub { return shift @keys };

    chdir $completion_root or die "chdir($completion_root): $!";

    my $output = '';
    open my $stdout, '>', \$output or die "open scalar stdout: $!";
    local *STDOUT = $stdout;

    is( Deed::Input::prompt_line( 'Copy to directory', path_complete => 1 ),
        'dest/', 'tab expands path text inside prompt_line' );

    chdir $saved_cwd or die "chdir($saved_cwd): $!";
};

subtest 'mark, unmark, and delete flag update entry state' => sub {
    my $m = Deed::Model->new( cwd => $root );
    set_cursor_to_name( $m, 'afile.txt' );

    $m->mark_current;
    ok( $m->current_entry->marked,    'mark_current marks entry' );
    ok( !$m->current_entry->del_flag, 'mark_current clears delete flag' );

    $m->flag_delete_current;
    ok( !$m->current_entry->marked,  'flag_delete_current clears mark' );
    ok( $m->current_entry->del_flag, 'flag_delete_current sets delete flag' );

    $m->unmark_current;
    ok( !$m->current_entry->marked,   'unmark_current clears mark' );
    ok( !$m->current_entry->del_flag, 'unmark_current clears delete flag' );
};

subtest 'marked_entries returns all marked rows' => sub {
    my $m = Deed::Model->new( cwd => $root );
    set_cursor_to_name( $m, 'afile.txt' );
    $m->mark_current;
    set_cursor_to_name( $m, 'bfile.txt' );
    $m->mark_current;

    my $marked = $m->marked_entries;
    is_deeply(
        [ sort map { $_->name } @$marked ],
        [ 'afile.txt', 'bfile.txt' ],
        'marked_entries returns marked files'
    );
};

subtest 'unmark_all clears marks across the whole listing' => sub {
    my $m = Deed::Model->new( cwd => $root );
    set_cursor_to_name( $m, 'afile.txt' );
    $m->mark_current;
    set_cursor_to_name( $m, 'bfile.txt' );
    $m->mark_current;
    set_cursor_to_name( $m, 'adir' );
    $m->flag_delete_current;

    $m->unmark_all;

    ok( !grep( $_->marked, @{ $m->entries } ), 'all marks are cleared' );
    set_cursor_to_name( $m, 'adir' );
    ok( !$m->current_entry->del_flag, 'delete flags are also cleared' );
};

subtest 'toggle_marks flips marks across the whole listing' => sub {
    my $m = Deed::Model->new( cwd => $root );
    set_cursor_to_name( $m, 'afile.txt' );
    $m->mark_current;
    set_cursor_to_name( $m, 'bfile.txt' );
    $m->flag_delete_current;

    $m->toggle_marks;

    my %state =
      map { $_->name => [ $_->marked, $_->del_flag ] } @{ $m->entries };
    is_deeply( $state{'afile.txt'}, [ 0, 0 ], 'marked entry becomes unmarked' );
    is_deeply(
        $state{'bfile.txt'},
        [ 1, 0 ],
        'delete-flagged entry becomes marked'
    );
    is_deeply( $state{'adir'}, [ 1, 0 ], 'unmarked entry becomes marked' );
};

subtest 'copy_marked_or_current_to copies current file when nothing marked' =>
  sub {
    my $copy_root = tempdir( CLEANUP => 1 );
    my $src_dir   = p( $copy_root, 'src' );
    my $dst_dir   = p( $copy_root, 'dst' );
    mkdir $src_dir or die;
    mkdir $dst_dir or die;
    my $src = p( $src_dir, 'one.txt' );
    write_file( $src, 'one-content\n' );

    my $m      = Deed::Model->new( cwd => $src_dir );
    set_cursor_to_name( $m, 'one.txt' );
    my $copied = $m->copy_marked_or_current_to($dst_dir);

    is( scalar(@$copied), 1, 'one file copied' );
    ok( -f p( $dst_dir, 'one.txt' ), 'destination file exists' );
    is( slurp_file( p( $dst_dir, 'one.txt' ) ),
        'one-content\n', 'copied content matches' );
  };

subtest 'copy_marked_or_current_to copies all marked files' => sub {
    my $copy_root = tempdir( CLEANUP => 1 );
    my $src_dir   = p( $copy_root, 'src' );
    my $dst_dir   = p( $copy_root, 'dst' );
    mkdir $src_dir or die;
    mkdir $dst_dir or die;
    write_file( p( $src_dir, 'a.txt' ), 'A' );
    write_file( p( $src_dir, 'b.txt' ), 'B' );
    write_file( p( $src_dir, 'c.txt' ), 'C' );

    my $m = Deed::Model->new( cwd => $src_dir );
    set_cursor_to_name( $m, 'a.txt' );
    $m->mark_current;
    set_cursor_to_name( $m, 'c.txt' );
    $m->mark_current;

    my $copied = $m->copy_marked_or_current_to($dst_dir);
    is( scalar(@$copied), 2, 'two marked files copied' );
    ok( -f p( $dst_dir,  'a.txt' ), 'first marked file copied' );
    ok( -f p( $dst_dir,  'c.txt' ), 'second marked file copied' );
    ok( !-e p( $dst_dir, 'b.txt' ), 'unmarked file not copied' );
};

subtest 'rename_marked_or_current_to renames current file' => sub {
    my $move_root = tempdir( CLEANUP => 1 );
    my $src_dir   = p( $move_root, 'src' );
    mkdir $src_dir or die;
    write_file( p( $src_dir, 'old.txt' ), 'old' );

    my $m       = Deed::Model->new( cwd => $src_dir );
    set_cursor_to_name( $m, 'old.txt' );
    my $renamed = $m->rename_marked_or_current_to( p( $src_dir, 'new.txt' ) );

    is( scalar(@$renamed), 1, 'one file renamed' );
    ok( -f p( $src_dir,  'new.txt' ), 'renamed file exists' );
    ok( !-e p( $src_dir, 'old.txt' ), 'old file name removed' );
};

subtest 'rename_marked_or_current_to moves marked files into directory' => sub {
    my $move_root = tempdir( CLEANUP => 1 );
    my $src_dir   = p( $move_root, 'src' );
    my $dst_dir   = p( $move_root, 'dst' );
    mkdir $src_dir or die;
    mkdir $dst_dir or die;
    write_file( p( $src_dir, 'a.txt' ), 'A' );
    write_file( p( $src_dir, 'b.txt' ), 'B' );

    my $m = Deed::Model->new( cwd => $src_dir );
    set_cursor_to_name( $m, 'a.txt' );
    $m->mark_current;
    set_cursor_to_name( $m, 'b.txt' );
    $m->mark_current;

    my $renamed = $m->rename_marked_or_current_to($dst_dir);

    is( scalar(@$renamed), 2, 'two marked files moved' );
    ok( -f p( $dst_dir,  'a.txt' ), 'first marked file moved' );
    ok( -f p( $dst_dir,  'b.txt' ), 'second marked file moved' );
    ok( !-e p( $src_dir, 'a.txt' ), 'first source removed' );
    ok( !-e p( $src_dir, 'b.txt' ), 'second source removed' );
};

subtest 'make_directory creates a child directory and reloads' => sub {
    my $mkdir_root = tempdir( CLEANUP => 1 );
    my $m          = Deed::Model->new( cwd => $mkdir_root );
    my $expected   = p( $m->cwd, 'newdir' );

    my $path = $m->make_directory('newdir');

    is( $path, $expected, 'make_directory returns full path' );
    ok( -d $path, 'directory created on disk' );
    ok( defined find_index( $m->entries, 'newdir' ),
        'directory appears after reload' );
};

subtest 'delete_flagged_entries deletes flagged files and reloads' => sub {
    my $del_root = tempdir( CLEANUP => 1 );
    write_file( p( $del_root, 'keep.txt' ), 'keep' );
    write_file( p( $del_root, 'drop.txt' ), 'drop' );

    my $m = Deed::Model->new( cwd => $del_root );
    set_cursor_to_name( $m, 'drop.txt' );
    $m->flag_delete_current;

    my $deleted = $m->delete_flagged_entries;
    is( scalar(@$deleted), 1, 'one file deleted' );
    ok( !-e p( $del_root, 'drop.txt' ), 'flagged file removed' );
    ok( -e p( $del_root,  'keep.txt' ), 'unflagged file preserved' );
    is_deeply( names( $m->entries ),
        [ '.', '..', 'keep.txt' ], 'model reloaded after deletion' );
};

subtest 'reload preserves marks and delete flags for surviving entries' => sub {
    my $m = Deed::Model->new( cwd => $root );
    set_cursor_to_name( $m, 'afile.txt' );
    $m->mark_current;
    set_cursor_to_name( $m, 'bfile.txt' );
    $m->flag_delete_current;

    $m->reload;

    set_cursor_to_name( $m, 'afile.txt' );
    ok( $m->current_entry->marked, 'mark survives reload' );
    set_cursor_to_name( $m, 'bfile.txt' );
    ok( $m->current_entry->del_flag, 'delete flag survives reload' );
};

subtest 'view render includes cwd, marks, and cursor highlight' => sub {
    my $m = Deed::Model->new( cwd => $root );
    set_cursor_to_name( $m, 'afile.txt' );
    $m->mark_current;
    $m->set_message('status here');

    my $view   = Deed::View->new;
    my $screen = $view->render( $m, cols => 200, rows => 8 );

    like( $screen, qr/deed\s+\Q$root\E/, 'render includes header cwd' );
    like( $screen, qr/\* afile\.txt/,    'render includes mark indicator' );
    like( $screen, qr/status here/,      'render includes status line' );
    like( $screen, qr/\e\[7m/, 'render uses inverse-video for cursor line' );
};

subtest 'app dispatch implements canonical navigation keys' => sub {
    my $page_root = tempdir( CLEANUP => 1 );
    for my $i ( 1 .. 30 ) {
        write_file( p( $page_root, sprintf( 'file%02d.txt', $i ) ), "$i\n" );
    }

    my $app = new_app($page_root);
    my $m   = $app->{model};
    $m->set_screen_rows(10);

    $app->_dispatch('j');
    is( $m->cursor, 1, 'j moves to next line' );

    $app->_dispatch('k');
    is( $m->cursor, 0, 'k moves to previous line' );

    $app->_dispatch('ctrl-f');
    ok( $m->cursor > 0, 'Ctrl-F pages down' );
    ok( $m->top > 0,    'Ctrl-F updates scroll' );

    my $after_page = $m->cursor;
    $app->_dispatch('ctrl-b');
    ok( $m->cursor < $after_page, 'Ctrl-B pages up' );
    is( $m->top, 0, 'Ctrl-B can return to the top' );
};

subtest 'app dispatch keeps arrow movement as temporary aliases' => sub {
    my $app = new_app($root);
    my $m   = $app->{model};

    $app->_dispatch('down');
    is( $m->cursor, 1, 'down arrow moves forward' );

    $app->_dispatch('up');
    is( $m->cursor, 0, 'up arrow moves backward' );
};

subtest 'app dispatch uses space and backspace as movement aliases' => sub {
    my $app = new_app($root);
    my $m   = $app->{model};

    $app->_dispatch(' ');
    is( $m->cursor, 1, 'space moves forward' );

    $app->_dispatch('backspace');
    is( $m->cursor, 0, 'backspace moves backward' );
};

subtest 'app dispatch uses gg for top and G for bottom of listing' => sub {
    my $page_root = tempdir( CLEANUP => 1 );
    for my $i ( 1 .. 30 ) {
        write_file( p( $page_root, sprintf( 'file%02d.txt', $i ) ), "$i\n" );
    }

    my $app = new_app($page_root);
    my $m   = $app->{model};
    $m->set_screen_rows(10);

    $app->_dispatch('G');
    is( $m->cursor, $#{ $m->entries }, 'G moves to the last entry' );
    ok( $m->top > 0, 'G updates scroll toward the bottom' );

    $app->_dispatch('g');
    $app->_dispatch('g');
    is( $m->cursor, 0, 'gg moves back to the first entry' );
    is( $m->top,    0, 'gg resets scroll to the top' );
};

subtest 'app dispatch uses caret for parent directory' => sub {
    my $app = new_app($dir_a);
    my $m   = $app->{model};

    $app->_dispatch('^');
    is( $m->cwd,                 $root,  'caret returns to parent directory' );
    is( $m->current_entry->name, 'adir', 'caret selects former child entry' );
};

subtest 'app dispatch uses slash for substring search' => sub {
    my $app = new_app($root);

    no warnings 'redefine';
    local *Deed::Input::prompt_line = sub { return 'BFI' };

    $app->_dispatch('/');
    is( $app->{model}->current_entry->name,
        'bfile.txt', 'slash jumps to substring match' );
    like(
        $app->{model}->message,
        qr/\AFound file: bfile\.txt\z/,
        'slash sets found status message'
    );
};

subtest 'app dispatch advances after marking with m' => sub {
    my $app = new_app($root);
    my $m   = $app->{model};
    set_cursor_to_name( $m, 'afile.txt' );

    $app->_dispatch('m');
    ok( $m->entries->[ find_index( $m->entries, 'afile.txt' ) ]->marked,
        'm marks the original entry' );
    is( $m->current_entry->name, 'bfile.txt',
        'm advances to the next entry after marking' );
};

subtest 'app dispatch keeps cursor in place when marking the last entry' => sub {
    my $app = new_app($root);
    my $m   = $app->{model};
    set_cursor_to_name( $m, 'bfile.txt' );

    $app->_dispatch('m');
    ok( $m->entries->[ find_index( $m->entries, 'bfile.txt' ) ]->marked,
        'm marks the last entry' );
    is( $m->current_entry->name, 'bfile.txt',
        'm stays on the last entry when there is no next row' );
};

subtest 'app dispatch advances after unmarking with u' => sub {
    my $app = new_app($root);
    my $m   = $app->{model};
    set_cursor_to_name( $m, 'afile.txt' );
    $m->mark_current;

    $app->_dispatch('u');
    ok( !$m->entries->[ find_index( $m->entries, 'afile.txt' ) ]->marked,
        'u unmarks the original entry' );
    is( $m->current_entry->name, 'bfile.txt',
        'u advances to the next entry after unmarking' );
};

subtest 'app dispatch keeps cursor in place when unmarking the last entry' =>
  sub {
    my $app = new_app($root);
    my $m   = $app->{model};
    set_cursor_to_name( $m, 'bfile.txt' );
    $m->mark_current;

    $app->_dispatch('u');
    ok( !$m->entries->[ find_index( $m->entries, 'bfile.txt' ) ]->marked,
        'u unmarks the last entry' );
    is( $m->current_entry->name, 'bfile.txt',
        'u stays on the last entry when there is no next row' );
};

subtest 'app dispatch advances after delete-flagging with d' => sub {
    my $app = new_app($root);
    my $m   = $app->{model};
    set_cursor_to_name( $m, 'afile.txt' );

    $app->_dispatch('d');
    ok( $m->entries->[ find_index( $m->entries, 'afile.txt' ) ]->del_flag,
        'd flags the original entry for deletion' );
    is( $m->current_entry->name, 'bfile.txt',
        'd advances to the next entry after delete-flagging' );
};

subtest 'app dispatch keeps cursor in place when delete-flagging the last entry'
  => sub {
    my $app = new_app($root);
    my $m   = $app->{model};
    set_cursor_to_name( $m, 'bfile.txt' );

    $app->_dispatch('d');
    ok( $m->entries->[ find_index( $m->entries, 'bfile.txt' ) ]->del_flag,
        'd flags the last entry for deletion' );
    is( $m->current_entry->name, 'bfile.txt',
        'd stays on the last entry when there is no next row' );
};

subtest 'app dispatch uses gp to jump to a directory path' => sub {
    my $app = new_app($root);

    no warnings 'redefine';
    local *Deed::Input::prompt_line = sub { return $dir_b };

    $app->_dispatch('g');
    $app->_dispatch('p');
    is( $app->{model}->cwd, $dir_b, 'gp changes cwd to the requested path' );
    like(
        $app->{model}->message,
        qr/\A\Q$dir_b\E\z/,
        'gp reports the entered directory path'
    );
};

subtest 'app dispatch uses gp to jump to a file path' => sub {
    my $app = new_app($dir_a);

    no warnings 'redefine';
    local *Deed::Input::prompt_line = sub { return $file_a };

    $app->_dispatch('g');
    $app->_dispatch('p');
    is( $app->{model}->cwd, $root, 'gp enters the file parent directory' );
    is( $app->{model}->current_entry->name, 'afile.txt',
        'gp selects the requested file entry' );
    like(
        $app->{model}->message,
        qr/\AFound file: afile\.txt\z/,
        'gp reports the selected file path as a file jump'
    );
};

subtest 'app dispatch uses gr to refresh' => sub {
    my $app = new_app($root);
    my $called = 0;

    no warnings qw(redefine once);
    local *Deed::Model::reload = sub {
        my ($self) = @_;
        $called++;
        return 1;
    };

    $app->_dispatch('g');
    $app->_dispatch('r');
    is( $called, 1, 'gr reloads the listing' );
    like( $app->{model}->message, qr/\ARefreshed\z/,
        'gr reports a refresh message' );
};

subtest 'app dispatch uses ctrl-o to jump back through older points' => sub {
    my $app = new_app($root);
    my $m   = $app->{model};

    no warnings 'redefine';
    local *Deed::Input::prompt_line = sub {
        my ($prompt) = @_;
        return 'BFI'   if $prompt eq 'Search';
        return $dir_a  if $prompt eq 'Go to path';
        die "unexpected prompt: $prompt";
    };

    set_cursor_to_name( $m, 'afile.txt' );
    $app->_dispatch('/');
    is( $m->current_entry->name, 'bfile.txt',
        'search moves to the matching file before jump-back' );

    $app->_dispatch('g');
    $app->_dispatch('p');
    is( $m->cwd, $dir_a, 'gp moves into the requested directory' );

    $app->_dispatch('ctrl-o');
    is( $m->cwd, $root, 'first ctrl-o returns to the prior directory' );
    is( $m->current_entry->name, 'bfile.txt',
        'first ctrl-o restores the search result location' );

    $app->_dispatch('ctrl-o');
    is( $m->cwd, $root, 'second ctrl-o remains in the original directory' );
    is( $m->current_entry->name, 'afile.txt',
        'second ctrl-o restores the pre-search location' );
};

subtest 'app dispatch uses ctrl-o after parent navigation' => sub {
    my $app = new_app($dir_a);
    my $m   = $app->{model};

    $app->_dispatch('^');
    is( $m->cwd, $root, 'caret moves to parent before jump-back' );

    $app->_dispatch('ctrl-o');
    is( $m->cwd, $dir_a, 'ctrl-o returns to the child directory' );
    is( $m->current_entry->name, '.',
        'ctrl-o restores the prior dot entry in the child directory' );
};

subtest 'app dispatch reports when ctrl-o has no older jump location' => sub {
    my $app = new_app($root);
    my $m   = $app->{model};
    set_cursor_to_name( $m, 'afile.txt' );

    $app->_dispatch('ctrl-o');
    is( $m->cwd, $root, 'ctrl-o leaves cwd alone when jump list is empty' );
    is( $m->current_entry->name, 'afile.txt',
        'ctrl-o leaves point alone when jump list is empty' );
    like( $m->message, qr/\ANo older jump location\z/,
        'ctrl-o reports an empty jump list' );
};

subtest 'app dispatch cancels slash search on esc' => sub {
    my $app = new_app($root);
    my $m   = $app->{model};
    set_cursor_to_name( $m, 'afile.txt' );

    no warnings 'redefine';
    local *Deed::Input::prompt_line = sub { return undef };

    $app->_dispatch('/');
    is( $m->current_entry->name, 'afile.txt', 'cancel leaves cursor in place' );
    like(
        $m->message,
        qr/\ASearch canceled\z/,
        'cancel sets search canceled message'
    );
};

subtest 'app dispatch uses n to repeat the previous search' => sub {
    my $search_root = tempdir( CLEANUP => 1 );
    write_file( p( $search_root, 'deed.pl' ),   '1' );
    write_file( p( $search_root, 'deed.t' ),    '2' );
    write_file( p( $search_root, 'notes.txt' ), '3' );
    my $app = new_app($search_root);

    no warnings 'redefine';
    local *Deed::Input::prompt_line = sub { return 'DEE' };

    $app->_dispatch('/');
    is( $app->{model}->current_entry->name,
        'deed.pl', 'first slash finds the first match' );

    $app->_dispatch('n');
    is( $app->{model}->current_entry->name,
        'deed.t', 'n advances to the next match' );
};

subtest
  'app dispatch uses n from the current cursor position without re-prompting'
  => sub {
    my $search_root = tempdir( CLEANUP => 1 );
    write_file( p( $search_root, 'deed.pl' ),   '1' );
    write_file( p( $search_root, 'deed.t' ),    '2' );
    write_file( p( $search_root, 'notes.txt' ), '3' );
    my $app = new_app($search_root);

    no warnings 'redefine';
    local *Deed::Input::prompt_line = sub { return 'dee' };

    $app->_dispatch('/');
    is( $app->{model}->current_entry->name,
        'deed.pl', 'first search finds deed.pl' );

    $app->_dispatch('j');
    $app->_dispatch('n');
    is( $app->{model}->current_entry->name,
        'deed.pl',
        'n searches from the current cursor position after another key' );
  };

subtest 'app dispatch reports missing slash search matches' => sub {
    my $app = new_app($root);
    my $m   = $app->{model};
    set_cursor_to_name( $m, 'afile.txt' );

    no warnings 'redefine';
    local *Deed::Input::prompt_line = sub { return 'zzz' };

    $app->_dispatch('/');
    is( $m->current_entry->name,
        'afile.txt', 'missing search leaves cursor in place' );
    like(
        $m->message,
        qr/\ANo match: zzz\z/,
        'slash reports missing substring match'
    );
};

subtest 'app dispatch reports missing previous search for n' => sub {
    my $app = new_app($root);

    $app->_dispatch('n');
    like(
        $app->{model}->message,
        qr/\ANo previous search\z/,
        'n reports when there is no previous search'
    );
};

subtest 'app dispatch uses uppercase C for copy' => sub {
    my $copy_root = tempdir( CLEANUP => 1 );
    my $src_dir   = p( $copy_root, 'src' );
    my $dst_dir   = p( $copy_root, 'dst' );
    mkdir $src_dir or die;
    mkdir $dst_dir or die;
    write_file( p( $src_dir, 'copyme.txt' ), 'payload' );

    my $app = new_app($src_dir);
    set_cursor_to_name( $app->{model}, 'copyme.txt' );

    no warnings 'redefine';
    local *Deed::Input::prompt_line = sub { return $dst_dir; };

    $app->_dispatch('C');
    ok( -f p( $dst_dir, 'copyme.txt' ), 'C copies current file' );
    like(
        $app->{model}->message,
        qr/\ACopied 1 item\(s\)\z/,
        'C sets copied status message'
    );
};

subtest 'app dispatch uses bang to run a shell command on marked files' => sub {
    my $app = new_app($root);
    my $m   = $app->{model};
    set_cursor_to_name( $m, 'afile.txt' );
    $m->mark_current;
    set_cursor_to_name( $m, 'bfile.txt' );
    $m->mark_current;
    my @got;

    no warnings 'redefine';
    local *Deed::Input::prompt_line      = sub { return 'wc -l' };
    local *Deed::App::_run_shell_command = sub {
        my ( $self, $cmd, $paths ) = @_;
        @got = ( $cmd, @$paths );
        return;
    };

    $app->_dispatch('!');
    is_deeply(
        \@got,
        [ 'wc -l', $file_a, $file_b ],
        'bang passes the command and marked paths'
    );
    like(
        $m->message,
        qr/\ARan shell command on 2 item\(s\)\z/,
        'bang reports the number of paths used'
    );
};

subtest 'app dispatch uses bang on the current file when nothing is marked' =>
  sub {
    my $app = new_app($root);
    my $m   = $app->{model};
    set_cursor_to_name( $m, 'afile.txt' );
    my @got;

    no warnings 'redefine';
    local *Deed::Input::prompt_line      = sub { return 'file' };
    local *Deed::App::_run_shell_command = sub {
        my ( $self, $cmd, $paths ) = @_;
        @got = ( $cmd, @$paths );
        return;
    };

    $app->_dispatch('!');
    is_deeply(
        \@got,
        [ 'file', $file_a ],
        'bang falls back to the current path when nothing is marked'
    );
    like(
        $m->message,
        qr/\ARan shell command on 1 item\(s\)\z/,
        'bang reports a single current path'
    );
  };

subtest
  'app dispatch uses o to open marked files with the system default app' =>
  sub {
    my $app = new_app($root);
    my $m   = $app->{model};
    set_cursor_to_name( $m, 'afile.txt' );
    $m->mark_current;
    set_cursor_to_name( $m, 'bfile.txt' );
    $m->mark_current;
    my @got;

    no warnings 'redefine';
    local *Deed::App::_open_with_system_app = sub {
        my ( $self, $paths ) = @_;
        @got = @$paths;
        return;
    };

    $app->_dispatch('o');
    is_deeply(
        \@got,
        [ $file_a, $file_b ],
        'o passes marked paths to the system opener'
    );
    like(
        $m->message,
        qr/\AOpened 2 item\(s\)\z/,
        'o reports the number of paths opened'
    );
  };

subtest 'app dispatch uses o on the current file when nothing is marked' =>
  sub {
    my $app = new_app($root);
    my $m   = $app->{model};
    set_cursor_to_name( $m, 'afile.txt' );
    my @got;

    no warnings 'redefine';
    local *Deed::App::_open_with_system_app = sub {
        my ( $self, $paths ) = @_;
        @got = @$paths;
        return;
    };

    $app->_dispatch('o');
    is_deeply( \@got, [$file_a],
        'o falls back to the current path when nothing is marked' );
    like(
        $m->message,
        qr/\AOpened 1 item\(s\)\z/,
        'o reports a single current path'
    );
  };

subtest 'app dispatch uses o on dot and dot-dot entries' => sub {
    my $app = new_app($dir_a);
    my $m   = $app->{model};
    my @got;

    no warnings 'redefine';
    local *Deed::App::_open_with_system_app = sub {
        my ( $self, $paths ) = @_;
        @got = @$paths;
        return;
    };

    set_cursor_to_name( $m, '.' );
    $app->_dispatch('o');
    is_deeply( \@got, [$dir_a], 'o on dot opens the current directory path' );

    set_cursor_to_name( $m, '..' );
    $app->_dispatch('o');
    is_deeply( \@got, [$root], 'o on dot-dot opens the parent directory path' );
};

subtest 'app dispatch rejects lowercase c' => sub {
    my $copy_root = tempdir( CLEANUP => 1 );
    my $src_dir   = p( $copy_root, 'src' );
    my $dst_dir   = p( $copy_root, 'dst' );
    mkdir $src_dir or die;
    mkdir $dst_dir or die;
    write_file( p( $src_dir, 'copyme.txt' ), 'payload' );

    my $app = new_app($src_dir);

    no warnings 'redefine';
    local *Deed::Input::prompt_line =
      sub { die 'prompt_line should not be called for lowercase c' };

    $app->_dispatch('c');
    ok( !-e p( $dst_dir, 'copyme.txt' ), 'lowercase c does not copy' );
    like(
        $app->{model}->message,
        qr/\AUnimplemented key: c\z/,
        'lowercase c is not implemented'
    );
};

subtest 'app dispatch uses t to toggle marks' => sub {
    my $app = new_app($root);
    my $m   = $app->{model};
    set_cursor_to_name( $m, 'afile.txt' );
    $m->mark_current;

    $app->_dispatch('t');

    set_cursor_to_name( $m, 'afile.txt' );
    ok( !$m->current_entry->marked, 't unmarks a marked file' );
    set_cursor_to_name( $m, 'bfile.txt' );
    ok( $m->current_entry->marked, 't marks an unmarked file' );
};

subtest 'app dispatch uses uppercase U to unmark all files' => sub {
    my $app = new_app($root);
    my $m   = $app->{model};
    set_cursor_to_name( $m, 'afile.txt' );
    $m->mark_current;
    set_cursor_to_name( $m, 'bfile.txt' );
    $m->mark_current;
    set_cursor_to_name( $m, 'adir' );
    $m->flag_delete_current;

    $app->_dispatch('U');

    ok( !grep( $_->marked, @{ $m->entries } ), 'U clears every mark' );
    set_cursor_to_name( $m, 'adir' );
    ok( !$m->current_entry->del_flag, 'U also clears delete flags' );
};

subtest 'cli writes the final cwd for shell wrappers' => sub {
    my $app      = new_app($root);
    my $m        = $app->{model};
    my $tmpdir   = tempdir( CLEANUP => 1 );
    my $cwd_file = p( $tmpdir, 'cwd.txt' );

    set_cursor_to_name( $m, 'adir' );
    $app->_dispatch('enter');

    Deed::CLI::write_cwd_file( $cwd_file, $m->cwd );
    is( slurp_file($cwd_file), "$dir_a\n",
        'cwd file stores the final browsed directory' );
};

subtest 'app dispatch uses R for rename' => sub {
    my $move_root = tempdir( CLEANUP => 1 );
    my $src_dir   = p( $move_root, 'src' );
    mkdir $src_dir or die;
    write_file( p( $src_dir, 'old.txt' ), 'payload' );

    my $app = new_app($src_dir);
    set_cursor_to_name( $app->{model}, 'old.txt' );

    no warnings 'redefine';
    local *Deed::Input::prompt_line = sub { return p( $src_dir, 'new.txt' ) };

    $app->_dispatch('R');
    ok( -f p( $src_dir, 'new.txt' ), 'R renames current file' );
    like(
        $app->{model}->message,
        qr/\ARenamed 1 item\(s\)\z/,
        'R sets renamed status message'
    );
};

subtest 'app dispatch uses plus for mkdir' => sub {
    my $mkdir_root = tempdir( CLEANUP => 1 );
    my $app        = new_app($mkdir_root);
    my $expected   = p( $app->{model}->cwd, 'newdir' );

    no warnings 'redefine';
    local *Deed::Input::prompt_line = sub { return 'newdir' };

    $app->_dispatch('+');
    ok( -d p( $mkdir_root, 'newdir' ), 'plus creates directory' );
    like(
        $app->{model}->message,
        qr/\ACreated \Q$expected\E\z/,
        'plus sets created status message'
    );
};

subtest 'prompt_line positions cursor at bottom row when rows arg is given' =>
  sub {
    my @keys = ('enter');

    no warnings 'redefine';
    local *Deed::Input::read_key = sub { return shift @keys };

    my $output = '';
    open my $stdout, '>', \$output or die "open scalar stdout: $!";
    local *STDOUT = $stdout;

    Deed::Input::prompt_line( 'Search', rows => 24 );
    like( $output, qr/\e\[24;1H/, 'prompt_line moves cursor to specified row' );
  };

subtest 'prompt_line bottom positioning is preserved on esc cancellation' =>
  sub {
    my @keys = ( 'a', 'esc' );

    no warnings 'redefine';
    local *Deed::Input::read_key = sub { return shift @keys };

    my $output = '';
    open my $stdout, '>', \$output or die "open scalar stdout: $!";
    local *STDOUT = $stdout;

    my $result = Deed::Input::prompt_line( 'Search', rows => 20 );
    ok( !defined $result, 'esc still cancels when rows is given' );
    like( $output, qr/\e\[20;1H/,
        'prompt was positioned at bottom row before esc' );
  };

subtest 'prompt_yes_no positions at bottom row when rows arg is given' => sub {
    my @keys = ( 'y', 'enter' );

    no warnings 'redefine';
    local *Deed::Input::read_key = sub { return shift @keys };

    my $output = '';
    open my $stdout, '>', \$output or die "open scalar stdout: $!";
    local *STDOUT = $stdout;

    ok( Deed::Input::prompt_yes_no( 'Delete 1 item(s)?', rows => 18 ),
        'prompt_yes_no still reads the yes response' );
    like( $output, qr/\e\[18;1H/,
        'prompt_yes_no moves cursor to specified row' );
};

subtest 'app dispatch passes rows to prompt_line for all prompts' => sub {
    my $app = new_app($root);
    $app->{rows} = 25;

    my %received;
    no warnings 'redefine';
    local *Deed::Input::prompt_yes_no = sub {
        my ( $prompt, %args ) = @_;
        $received{$prompt} = {
            rows          => $args{rows},
            path_complete => 0,
        };
        return 0;
    };
    local *Deed::Input::prompt_line = sub {
        my ( $prompt, %args ) = @_;
        $received{$prompt} = {
            rows          => $args{rows},
            path_complete => $args{path_complete} ? 1 : 0,
        };
        return undef;
    };

    $app->_dispatch('/');
    is( $received{'Search'}{rows}, 25, 'slash passes rows to prompt_line' );
    ok( !$received{'Search'}{path_complete},
        'slash prompt does not enable path completion' );

    $app->_dispatch('!');
    is( $received{'Shell command'}{rows}, 25,
        'bang passes rows to prompt_line' );
    ok( !$received{'Shell command'}{path_complete},
        'bang prompt does not enable path completion' );

    set_cursor_to_name( $app->{model}, 'afile.txt' );
    $app->{model}->flag_delete_current;
    $app->_dispatch('x');
    is( $received{'Delete 1 item(s)?'}{rows}, 25,
        'x passes rows to prompt_yes_no' );

    $app->_dispatch('C');
    is( $received{'Copy to directory'}{rows}, 25,
        'C passes rows to prompt_line' );
    ok( $received{'Copy to directory'}{path_complete},
        'C enables path completion' );

    $app->_dispatch('R');
    is( $received{'Rename to'}{rows}, 25, 'R passes rows to prompt_line' );
    ok( $received{'Rename to'}{path_complete},
        'R enables path completion' );

    $app->_dispatch('g');
    $app->_dispatch('p');
    is( $received{'Go to path'}{rows}, 25, 'gp passes rows to prompt_line' );
    ok( $received{'Go to path'}{path_complete},
        'gp enables path completion' );

    $app->_dispatch('+');
    is( $received{'Create directory'}{rows}, 25,
        'plus passes rows to prompt_line' );
    ok( !$received{'Create directory'}{path_complete},
        'plus prompt does not enable path completion' );
};

done_testing;
