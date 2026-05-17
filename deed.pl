#!/usr/bin/env perl
use strict;
use warnings;
use utf8;

package Deed::Util {
    use strict;
    use warnings;
    use Exporter 'import';
    use Cwd qw(abs_path getcwd);
    use File::Spec;

    our @EXPORT_OK = qw(
      clamp
      visible_width
      shorten
      join_path
      parent_dir
      basename
      shell_quote
      fmt_error
    );

    sub clamp {
        my ( $x, $lo, $hi ) = @_;
        return $lo if $x < $lo;
        return $hi if $x > $hi;
        return $x;
    }

    sub visible_width {
        my ($s) = @_;
        $s = '' unless defined $s;
        $s =~ s/\e\[[0-9;]*[A-Za-z]//g;
        return length $s;
    }

    sub shorten {
        my ( $s, $max ) = @_;
        $s = '' unless defined $s;
        return ''         if !defined($max) || $max <= 0;
        return $s         if length($s) <= $max;
        return '.' x $max if $max <= 3;
        return substr( $s, 0, $max - 3 ) . '...';
    }

    sub join_path {
        return File::Spec->catfile(@_);
    }

    sub parent_dir {
        my ($dir)  = @_;
        my $parent = File::Spec->catdir( $dir, File::Spec->updir );
        my $abs    = abs_path($parent);
        return defined($abs) ? $abs : $dir;
    }

    sub basename {
        my ($path) = @_;
        my ( undef, undef, $file ) = File::Spec->splitpath($path);
        return $file;
    }

    sub shell_quote {
        my ($s) = @_;
        $s = '' unless defined $s;
        $s =~ s/'/'"'"'/g;
        return "'$s'";
    }

    sub fmt_error {
        my ($s) = @_;
        $s //= 'unknown error';
        $s =~ s/\s+/ /g;
        return $s;
    }
}

package Deed::Entry {
    use strict;
    use warnings;

    sub new {
        my ( $class, %args ) = @_;
        return bless {
            name     => $args{name},
            path     => $args{path},
            is_dir   => $args{is_dir}  ? 1 : 0,
            is_link  => $args{is_link} ? 1 : 0,
            size     => $args{size},
            mode     => $args{mode},
            marked   => $args{marked}   ? 1 : 0,
            del_flag => $args{del_flag} ? 1 : 0,
        }, $class;
    }

    sub name     { $_[0]->{name} }
    sub path     { $_[0]->{path} }
    sub is_dir   { $_[0]->{is_dir} }
    sub is_link  { $_[0]->{is_link} }
    sub size     { $_[0]->{size} }
    sub mode     { $_[0]->{mode} }
    sub marked   { $_[0]->{marked} }
    sub del_flag { $_[0]->{del_flag} }

    sub set_marked   { $_[0]->{marked}   = $_[1] ? 1 : 0 }
    sub set_del_flag { $_[0]->{del_flag} = $_[1] ? 1 : 0 }
}

package Deed::FS {
    use strict;
    use warnings;
    use File::Copy qw(copy);
    use File::Spec;
    use Cwd qw(abs_path);

    sub list_dir {
        my ($dir) = @_;
        opendir my $dh, $dir or die "opendir($dir): $!";
        my @names = readdir $dh;
        closedir $dh;

        my @entries;
        for my $name (@names) {
            my $path =
                $name eq '.'
              ? $dir
              : $name eq '..'
              ? Deed::Util::parent_dir($dir)
              : Deed::Util::join_path( $dir, $name );
            my @l    = lstat($path);
            push @entries,
              Deed::Entry->new(
                name    => $name,
                path    => $path,
                is_dir  => -d _,
                is_link => -l _,
                size    => $l[7],
                mode    => $l[2],
              );
        }

        @entries = sort {
                 _special_rank( $a->name ) <=> _special_rank( $b->name )
              || $b->is_dir <=> $a->is_dir
              || lc( $a->name ) cmp lc( $b->name )
              || $a->name cmp $b->name
        } @entries;

        return \@entries;
    }

    sub _special_rank {
        my ($name) = @_;
        return 0 if $name eq '.';
        return 1 if $name eq '..';
        return 2;
    }

    sub copy_path {
        my ( $src, $dest_dir ) = @_;
        die "destination is not a directory" unless -d $dest_dir;
        my ( undef, undef, $base ) = File::Spec->splitpath($src);
        my $dest = File::Spec->catfile( $dest_dir, $base );

        if ( -d $src ) {
            die "directory copy not yet supported";
        }

        copy( $src, $dest ) or die "copy($src, $dest): $!";
        return $dest;
    }

    sub rename_path {
        my ( $src, $dest ) = @_;
        rename( $src, $dest ) or die "rename($src, $dest): $!";
        return $dest;
    }

    sub make_dir {
        my ($path) = @_;
        mkdir($path) or die "mkdir($path): $!";
        return $path;
    }

    sub delete_path {
        my ($path) = @_;
        if ( -d $path && !-l $path ) {
            rmdir($path) or die "rmdir($path): $!";
        }
        else {
            unlink($path) or die "unlink($path): $!";
        }
        return 1;
    }
}

package Deed::Model {
    use strict;
    use warnings;
    use Cwd          qw(abs_path getcwd);
    use Scalar::Util qw(looks_like_number);

    sub new {
        my ( $class, %args ) = @_;
        my $cwd  = $args{cwd} // getcwd();
        my $self = bless {
            cwd         => '',
            entries     => [],
            cursor      => 0,
            top         => 0,
            jump_list   => [],
            screen_rows => 24,
            message     => '',
            last_error  => '',
            last_search => '',
        }, $class;
        $self->_set_cwd($cwd);
        $self->reload;
        return $self;
    }

    sub cwd         { $_[0]->{cwd} }
    sub entries     { $_[0]->{entries} }
    sub cursor      { $_[0]->{cursor} }
    sub top         { $_[0]->{top} }
    sub screen_rows { $_[0]->{screen_rows} }
    sub message     { $_[0]->{message} }
    sub last_search { $_[0]->{last_search} }

    sub set_screen_rows {
        my ( $self, $rows ) = @_;
        $self->{screen_rows} = $rows;
        $self->_fix_scroll;
    }

    sub set_message {
        my ( $self, $msg ) = @_;
        $self->{message} = $msg // '';
    }

    sub clear_message {
        my ($self) = @_;
        $self->{message} = '';
    }

    sub location_snapshot {
        my ($self) = @_;
        my $entry = $self->current_entry;
        return {
            cwd        => $self->{cwd},
            cursor     => $self->{cursor},
            entry_name => $entry ? $entry->name : undef,
        };
    }

    sub record_jump_location {
        my ( $self, $loc ) = @_;
        return unless $loc && defined $loc->{cwd};
        my $top = $self->{jump_list}[-1];
        return if locations_equal( $top, $loc );
        push @{ $self->{jump_list} }, { %$loc };
        return scalar @{ $self->{jump_list} };
    }

    sub jump_back {
        my ($self) = @_;
        my $loc = pop @{ $self->{jump_list} } or return undef;
        $self->_restore_location($loc);
        return $loc;
    }

    sub locations_equal {
        my ( $a, $b ) = @_;
        return 0 unless $a && $b;
        return 0 unless ( $a->{cwd} // '' ) eq ( $b->{cwd} // '' );

        my $a_name = defined $a->{entry_name} ? $a->{entry_name} : '';
        my $b_name = defined $b->{entry_name} ? $b->{entry_name} : '';
        return 0 unless $a_name eq $b_name;

        return ( $a->{cursor} // 0 ) == ( $b->{cursor} // 0 );
    }

    sub current_entry {
        my ($self) = @_;
        return undef unless @{ $self->{entries} };
        return $self->{entries}[ $self->{cursor} ];
    }

    sub reload {
        my ($self) = @_;
        my $old_name =
          eval { $self->current_entry ? $self->current_entry->name : undef };
        my %old_state = map {
            $_->name => {
                marked   => $_->marked,
                del_flag => $_->del_flag,
            }
        } @{ $self->{entries} };
        my $entries = Deed::FS::list_dir( $self->{cwd} );

        for my $e (@$entries) {
            my $state = $old_state{ $e->name } or next;
            $e->set_marked( $state->{marked} );
            $e->set_del_flag( $state->{del_flag} );
        }

        $self->{entries} = $entries;

        if ( defined $old_name ) {
            my $i = 0;
            for my $e (@$entries) {
                if ( $e->name eq $old_name ) {
                    $self->{cursor} = $i;
                    last;
                }
                $i++;
            }
        }

        $self->{cursor} =
          Deed::Util::clamp( $self->{cursor}, 0, @$entries ? $#$entries : 0 );
        $self->_fix_scroll;
        return 1;
    }

    sub _set_cwd {
        my ( $self, $cwd ) = @_;
        my $target = abs_path($cwd) // $cwd;
        chdir($target) or die "chdir($target): $!";
        $self->{cwd} = getcwd();
        return $self->{cwd};
    }

    sub _restore_location {
        my ( $self, $loc ) = @_;
        $self->_set_cwd( $loc->{cwd} );
        $self->reload;

        my $found = 0;
        if ( defined $loc->{entry_name} ) {
            my $i = 0;
            for my $e ( @{ $self->{entries} } ) {
                if ( $e->name eq $loc->{entry_name} ) {
                    $self->{cursor} = $i;
                    $found = 1;
                    last;
                }
                $i++;
            }
        }

        if ( !$found ) {
            $self->{cursor} = Deed::Util::clamp(
                $loc->{cursor} // 0,
                0,
                @{ $self->{entries} } ? $#{ $self->{entries} } : 0
            );
        }

        $self->_fix_scroll;
        return 1;
    }

    sub move_up {
        my ($self) = @_;
        return unless @{ $self->{entries} };
        $self->{cursor}-- if $self->{cursor} > 0;
        $self->_fix_scroll;
    }

    sub move_down {
        my ($self) = @_;
        return unless @{ $self->{entries} };
        $self->{cursor}++ if $self->{cursor} < $#{ $self->{entries} };
        $self->_fix_scroll;
    }

    sub page_up {
        my ($self) = @_;
        my $step = $self->_body_rows;
        $self->{cursor} -= $step;
        $self->{cursor} = 0 if $self->{cursor} < 0;
        $self->_fix_scroll;
    }

    sub page_down {
        my ($self) = @_;
        my $step   = $self->_body_rows;
        my $max    = $#{ $self->{entries} };
        $self->{cursor} += $step;
        $self->{cursor} = $max if $self->{cursor} > $max;
        $self->_fix_scroll;
    }

    sub move_top {
        my ($self) = @_;
        $self->{cursor} = 0;
        $self->_fix_scroll;
    }

    sub move_bottom {
        my ($self) = @_;
        return unless @{ $self->{entries} };
        $self->{cursor} = $#{ $self->{entries} };
        $self->_fix_scroll;
    }

    sub goto_parent {
        my ($self) = @_;
        my $child  = Deed::Util::basename( $self->{cwd} );
        my $par    = Deed::Util::parent_dir( $self->{cwd} );
        return if $par eq $self->{cwd};
        $self->_set_cwd($par);
        $self->reload;
        my $i = 0;
        for my $e ( @{ $self->{entries} } ) {
            if ( $e->name eq $child ) {
                $self->{cursor} = $i;
                last;
            }
            $i++;
        }
        $self->_fix_scroll;
    }

    sub jump_to_path {
        my ( $self, $path ) = @_;
        die "path is empty" unless defined $path && length $path;

        my $target = abs_path($path);
        die "no such path: $path" unless defined $target && -e $target;

        if ( -d $target ) {
            $self->_set_cwd($target);
            $self->{cursor} = 0;
            $self->{top}    = 0;
            $self->reload;
            return ( 'dir', $target );
        }

        my $parent = Deed::Util::parent_dir($target);
        my $name   = Deed::Util::basename($target);
        $self->_set_cwd($parent);
        $self->reload;

        my $i = 0;
        for my $e ( @{ $self->{entries} } ) {
            if ( $e->name eq $name ) {
                $self->{cursor} = $i;
                last;
            }
            $i++;
        }
        $self->_fix_scroll;
        return ( 'file', $target );
    }

    sub select_search_match {
        my ( $self, $query, %args ) = @_;
        return undef unless defined $query && length $query;

        my $start = $args{start};
        $start = 0 unless defined($start) && looks_like_number($start);

        my @indices = 0 .. $#{ $self->{entries} };
        if (@indices) {
            $start   = 0        if $start < 0;
            $start   = @indices if $start > @indices;
            @indices = ( $start .. $#indices, 0 .. $start - 1 );
        }

        my $needle = lc $query;
        for my $i (@indices) {
            my $entry = $self->{entries}[$i];
            next unless index( lc( $entry->name ), $needle ) >= 0;
            $self->{cursor} = $i;
            $self->_fix_scroll;
            $self->{last_search} = $query;
            return $entry;
        }

        return undef;
    }

    sub enter_current {
        my ($self) = @_;
        my $e = $self->current_entry or return ( 'none', undef );
        if ( $e->is_dir ) {
            $self->_set_cwd( $e->path );
            $self->{cursor} = 0;
            $self->{top}    = 0;
            $self->reload;
            return ( 'dir', $e->path );
        }
        return ( 'file', $e->path );
    }

    sub mark_current {
        my ($self) = @_;
        my $e = $self->current_entry or return;
        $e->set_marked(1);
        $e->set_del_flag(0);
    }

    sub unmark_current {
        my ($self) = @_;
        my $e = $self->current_entry or return;
        $e->set_marked(0);
        $e->set_del_flag(0);
    }

    sub unmark_all {
        my ($self) = @_;
        for my $e ( @{ $self->{entries} } ) {
            $e->set_marked(0);
            $e->set_del_flag(0);
        }
    }

    sub flag_delete_current {
        my ($self) = @_;
        my $e = $self->current_entry or return;
        $e->set_del_flag(1);
        $e->set_marked(0);
    }

    sub toggle_marks {
        my ($self) = @_;
        for my $e ( @{ $self->{entries} } ) {
            if ( $e->del_flag ) {
                $e->set_del_flag(0);
                $e->set_marked(1);
            }
            else {
                $e->set_marked( !$e->marked );
            }
        }
    }

    sub marked_entries {
        my ($self) = @_;
        return [ grep { $_->marked } @{ $self->{entries} } ];
    }

    sub delete_flagged_entries {
        my ($self) = @_;
        my @flagged = grep { $_->del_flag } @{ $self->{entries} };
        my @deleted;
        for my $e (@flagged) {
            Deed::FS::delete_path( $e->path );
            push @deleted, $e->path;
        }
        $self->reload;
        return \@deleted;
    }

    sub copy_marked_or_current_to {
        my ( $self, $dest_dir ) = @_;
        my @src = grep { $_->marked } @{ $self->{entries} };
        @src = ( $self->current_entry ) unless @src;
        my @copied;
        for my $e (@src) {
            push @copied, Deed::FS::copy_path( $e->path, $dest_dir );
        }
        $self->reload;
        return \@copied;
    }

    sub rename_marked_or_current_to {
        my ( $self, $dest ) = @_;
        my @src = grep { $_->marked } @{ $self->{entries} };
        @src = ( $self->current_entry ) unless @src;
        die "nothing selected" unless @src;

        my @renamed;
        if ( @src > 1 ) {
            die "destination is not a directory" unless -d $dest;
            for my $e (@src) {
                my $target = Deed::Util::join_path( $dest, $e->name );
                push @renamed, Deed::FS::rename_path( $e->path, $target );
            }
        }
        else {
            my $src_path = $src[0]->path;
            my $target   = $dest;

            if ( -d $dest ) {
                $target = Deed::Util::join_path( $dest, $src[0]->name );
            }

            push @renamed, Deed::FS::rename_path( $src_path, $target );
        }

        $self->reload;
        return \@renamed;
    }

    sub make_directory {
        my ( $self, $name ) = @_;
        die "directory name is empty" unless defined $name && length $name;
        my $path = Deed::Util::join_path( $self->{cwd}, $name );
        Deed::FS::make_dir($path);
        $self->reload;
        return $path;
    }

    sub _body_rows {
        my ($self) = @_;
        my $rows = $self->{screen_rows} - 2;
        return $rows > 1 ? $rows : 1;
    }

    sub _fix_scroll {
        my ($self) = @_;
        my $body = $self->_body_rows;
        my $max_top =
          @{ $self->{entries} } > $body ? @{ $self->{entries} } - $body : 0;

        if ( $self->{cursor} < $self->{top} ) {
            $self->{top} = $self->{cursor};
        }
        elsif ( $self->{cursor} >= $self->{top} + $body ) {
            $self->{top} = $self->{cursor} - $body + 1;
        }

        $self->{top} = Deed::Util::clamp( $self->{top}, 0, $max_top );
    }
}

package Deed::View {
    use strict;
    use warnings;

    sub new {
        my ( $class, %args ) = @_;
        return bless {}, $class;
    }

    sub render {
        my ( $self, $model, %args ) = @_;
        my $cols      = $args{cols} // 80;
        my $rows      = $args{rows} // 24;
        my $body_rows = $rows - 2;
        $body_rows = 1 if $body_rows < 1;

        my $out = '';
        $out .= "\e[?25l";      # hide cursor
        $out .= "\e[H\e[2J";    # home + clear

        my $title = 'deed  ' . $model->cwd;
        $out .= _line( $title, $cols ) . "\n";

        my $entries = $model->entries;
        my $top     = $model->top;
        my $cur     = $model->cursor;

        for my $row ( 0 .. $body_rows - 1 ) {
            my $idx = $top + $row;
            if ( $idx <= $#$entries ) {
                my $e    = $entries->[$idx];
                my $mark = $e->del_flag ? 'D' : $e->marked ? '*' : ' ';
                my $type = $e->is_dir   ? '/' : ' ';
                my $name = $e->name . $type;
                my $line = sprintf( "%s %s", $mark, $name );
                $line = Deed::Util::shorten( $line, $cols );
                if ( $idx == $cur ) {
                    $out .= "\e[7m" . _line( $line, $cols ) . "\e[0m\n";
                }
                else {
                    $out .= _line( $line, $cols ) . "\n";
                }
            }
            else {
                $out .= _line( '', $cols ) . "\n";
            }
        }

        my $msg = $model->message // '';
        $out .= _line( $msg, $cols );
        $out .= "\e[H";
        return $out;
    }

    sub _line {
        my ( $s, $cols ) = @_;
        $s = '' unless defined $s;
        my $w = Deed::Util::visible_width($s);
        if ( $w < $cols ) {
            return $s . ( ' ' x ( $cols - $w ) );
        }
        return Deed::Util::shorten( $s, $cols );
    }
}

package Deed::Input {
    use strict;
    use warnings;
    use File::Spec;
    use Term::ReadKey;

    sub read_key {
        my $k = ReadKey(0);
        return undef unless defined $k;

        return 'ctrl-b'    if $k eq "\x02";
        return 'ctrl-f'    if $k eq "\x06";
        return 'ctrl-o'    if $k eq "\x0f";
        return 'enter'     if $k eq "\r"   || $k eq "\n";
        return 'tab'       if $k eq "\t";
        return 'backspace' if $k eq "\x7f" || $k eq "\x08";
        return 'pageup'    if $k eq "\e[5~";
        return 'pagedown'  if $k eq "\e[6~";

        if ( $k eq "\e" ) {
            my $n1 = ReadKey(-1);
            return 'esc' unless defined $n1;
            if ( $n1 eq '[' ) {
                my $n2 = ReadKey(0);
                return 'up'    if $n2 eq 'A';
                return 'down'  if $n2 eq 'B';
                return 'right' if $n2 eq 'C';
                return 'left'  if $n2 eq 'D';
                if ( $n2 =~ /[0-9]/ ) {
                    my $n3 = ReadKey(0);
                    return 'pageup'   if $n2 eq '5' && $n3 eq '~';
                    return 'pagedown' if $n2 eq '6' && $n3 eq '~';
                    return 'delete'   if $n2 eq '3' && $n3 eq '~';
                }
            }
            return 'esc';
        }

        return $k;
    }

    sub complete_path {
        my ( $line, %args ) = @_;
        my $default = $args{default} // '';
        my $seed    = length($line) ? $line : $default;
        return $line unless defined $seed && length $seed;

        my ( $dir_text, $fragment, $scan_dir ) =
          _split_path_for_completion($seed);
        return $line unless defined $scan_dir && -d $scan_dir;

        opendir my $dh, $scan_dir or return $line;
        my @names = grep { $_ ne '.' && $_ ne '..' } readdir $dh;
        closedir $dh;

        my @matches = sort {
                 lc($a) cmp lc($b)
              || $a cmp $b
        } map {
            my $candidate = $dir_text . $_;
            my $full_path = File::Spec->catfile( $scan_dir, $_ );
            $candidate .= '/' if -d $full_path;
            $candidate;
          } grep {
            index( $_, $fragment ) == 0;
        } @names;

        return $line unless @matches;
        return $matches[0] if @matches == 1;

        my $common = _longest_common_prefix(@matches);
        return length($common) > length($seed) ? $common : $line;
    }

    sub _split_path_for_completion {
        my ($path) = @_;
        my $ends_with_sep = $path =~ m{[\\/]\z};
        my ( $vol, $dirs, $file ) = File::Spec->splitpath($path);
        $file = '' if $ends_with_sep;
        my $dir_text = $vol . $dirs;
        my $scan_dir =
          length($dir_text) ? File::Spec->catpath( $vol, $dirs, '' ) : '.';
        my $fragment = $ends_with_sep ? '' : $file;
        return ( $dir_text, $fragment, $scan_dir );
    }

    sub _longest_common_prefix {
        my @items = @_;
        return '' unless @items;

        my $prefix = shift @items;
        for my $item (@items) {
            my $max = length($prefix) < length($item)
              ? length($prefix)
              : length($item);
            my $i = 0;
            $i++ while $i < $max
              && substr( $prefix, $i, 1 ) eq substr( $item, $i, 1 );
            $prefix = substr( $prefix, 0, $i );
            last unless length $prefix;
        }

        return $prefix;
    }

    sub prompt_line {
        my ( $prompt, %args ) = @_;
        my $default       = $args{default} // '';
        my $rows          = $args{rows};
        my $path_complete = $args{path_complete} ? 1 : 0;

        print "\e[?25h";

        if ( defined $rows && $rows > 0 ) {
            print "\e[${rows};1H\e[2K";    # move to bottom row, clear it
        }
        else {
            print "\n";
        }

        my $line   = '';
        my $render = sub {
            print "\r\e[2K$prompt";
            print " [$default]" if length $default;
            print ": $line";
        };

        $render->();

        while (1) {
            my $k = read_key();
            next unless defined $k;

            if ( $k eq 'enter' ) {
                print "\n";
                return length($line) ? $line : $default;
            }

            if ( $k eq 'esc' ) {
                print "\n";
                return undef;
            }

            if ( $k eq 'backspace' ) {
                chop $line if length $line;
                $render->();
                next;
            }

            if ( $k eq 'tab' ) {
                if ($path_complete) {
                    my $completed = complete_path( $line, default => $default );
                    if ( $completed ne $line ) {
                        $line = $completed;
                        $render->();
                    }
                }
                next;
            }

            next unless length($k) == 1;
            next if ord($k) < 32 || ord($k) == 127;

            $line .= $k;
            $render->();
        }
    }

    sub prompt_yes_no {
        my ( $prompt, %args ) = @_;
        my $rows = $args{rows};
        print "\e[?25h";
        if ( defined $rows && $rows > 0 ) {
            print "\e[${rows};1H\e[2K";
        }
        else {
            print "\n";
        }

        my $line   = '';
        my $render = sub {
            print "\r\e[2K$prompt [y/N]: $line";
        };

        $render->();

        while (1) {
            my $k = read_key();
            next unless defined $k;

            if ( $k eq 'enter' ) {
                print "\n";
                return length($line) && lc($line) eq 'y';
            }

            if ( $k eq 'esc' ) {
                print "\n";
                return undef;
            }

            if ( $k eq 'backspace' ) {
                chop $line if length $line;
                $render->();
                next;
            }

            next unless length($k) == 1;
            next if ord($k) < 32 || ord($k) == 127;

            $line .= $k;
            $render->();
        }
    }
}

package Deed::App {
    use strict;
    use warnings;
    use Term::ReadKey;

    sub new {
        my ( $class, %args ) = @_;
        my $self = bless {
            model  => Deed::Model->new( cwd => $args{cwd} ),
            view   => Deed::View->new,
            editor => $ENV{VISUAL} || $ENV{EDITOR} || 'vi',
            prefix => '',
            quit   => 0,
        }, $class;
        return $self;
    }

    sub run {
        my ($self) = @_;
        local $SIG{INT}   = sub { $self->_cleanup; exit 130 };
        local $SIG{TERM}  = sub { $self->_cleanup; exit 143 };
        local $SIG{WINCH} = sub { $self->_resize };

        ReadMode('raw');
        $self->_resize;
        $self->{model}->set_message(
"j/k move, Space/Backspace and arrows alias movement, . and .. shown, RET edit, o system-open, Ctrl-B/Ctrl-F page, Ctrl-O jump back, gg top, G bottom, gr refresh, gp goto path, ^ parent, / search, n next match, m/u/U/t marks, ! shell on marks, d flag delete, x execute, C copy, R rename, + mkdir, Tab completes paths in C/R/gp, q quit"
        );
        $self->_draw;

        while ( !$self->{quit} ) {
            my $k = Deed::Input::read_key();
            next unless defined $k;
            eval { $self->_dispatch($k) };
            if ($@) {
                $self->{model}
                  ->set_message( 'Error: ' . Deed::Util::fmt_error($@) );
            }
            $self->_draw unless $self->{quit};
        }

        $self->_cleanup;
        return 0;
    }

    sub _maybe_record_jump {
        my ( $self, $before ) = @_;
        return unless $before;
        my $after = $self->{model}->location_snapshot;
        return if Deed::Model::locations_equal( $before, $after );
        $self->{model}->record_jump_location($before);
    }

    sub _dispatch {
        my ( $self, $k ) = @_;
        my $m = $self->{model};

        if ( length $self->{prefix} ) {
            my $prefix = delete $self->{prefix};
            if ( $prefix eq 'g' ) {
                return $self->_dispatch_g_command($k);
            }
        }

        if ( $k eq 'j' || $k eq 'down' || $k eq ' ' ) {
            $m->move_down;
        }
        elsif ( $k eq 'k' || $k eq 'up' || $k eq 'backspace' ) {
            $m->move_up;
        }
        elsif ( $k eq 'ctrl-f' || $k eq 'pagedown' ) {
            $m->page_down;
        }
        elsif ( $k eq 'ctrl-b' || $k eq 'pageup' ) {
            $m->page_up;
        }
        elsif ( $k eq 'ctrl-o' ) {
            my $loc = $m->jump_back;
            if ($loc) {
                $m->set_message('Jumped back');
            }
            else {
                $m->set_message('No older jump location');
            }
        }
        elsif ( $k eq 'g' ) {
            $self->{prefix} = 'g';
        }
        elsif ( $k eq 'G' ) {
            $m->move_bottom;
        }
        elsif ( $k eq '^' ) {
            my $before = $m->location_snapshot;
            $m->goto_parent;
            $self->_maybe_record_jump($before);
        }
        elsif ( $k eq '/' ) {
            my $query =
              Deed::Input::prompt_line( 'Search', rows => $self->{rows} );
            if ( !defined $query || $query eq '' ) {
                $m->set_message('Search canceled');
                return;
            }

            my $before = $m->location_snapshot;
            my $entry = $m->select_search_match($query);
            if ($entry) {
                $self->_maybe_record_jump($before);
                my $kind = $entry->is_dir ? 'directory' : 'file';
                $m->set_message( "Found $kind: " . $entry->name );
            }
            else {
                $m->set_message("No match: $query");
            }
        }
        elsif ( $k eq 'n' ) {
            if ( !length $m->last_search ) {
                $m->set_message('No previous search');
            }
            else {
                my $before = $m->location_snapshot;
                my $entry = $m->select_search_match( $m->last_search,
                    start => $m->cursor + 1 );
                if ($entry) {
                    $self->_maybe_record_jump($before);
                    my $kind = $entry->is_dir ? 'directory' : 'file';
                    $m->set_message( "Found $kind: " . $entry->name );
                }
                else {
                    $m->set_message( 'No match: ' . $m->last_search );
                }
            }
        }
        elsif ( $k eq 'enter' ) {
            my $before = $m->location_snapshot;
            my ( $kind, $path ) = $m->enter_current;
            if ( $kind eq 'file' ) {
                $self->_edit_file($path);
                $m->reload;
                $m->set_message("Edited $path");
            }
            elsif ( $kind eq 'dir' ) {
                $self->_maybe_record_jump($before);
                $m->set_message($path);
            }
        }
        elsif ( $k eq 'm' ) {
            $m->mark_current;
            $m->move_down;
        }
        elsif ( $k eq 'u' ) {
            $m->unmark_current;
            $m->move_down;
        }
        elsif ( $k eq 'U' ) {
            $m->unmark_all;
        }
        elsif ( $k eq 't' ) {
            $m->toggle_marks;
        }
        elsif ( $k eq '!' ) {
            my $cmd = Deed::Input::prompt_line( 'Shell command',
                rows => $self->{rows} );
            if ( !defined $cmd || $cmd eq '' ) {
                $m->set_message('Shell command canceled');
            }
            else {
                my @paths = @{ $self->_selected_paths };
                if ( !@paths ) {
                    $m->set_message('No files selected');
                }
                else {
                    $self->_run_shell_command( $cmd, \@paths );
                    $m->reload;
                    $m->set_message(
                        'Ran shell command on ' . scalar(@paths) . ' item(s)' );
                }
            }
        }
        elsif ( $k eq 'o' ) {
            my @paths = @{ $self->_selected_paths };
            if ( !@paths ) {
                $m->set_message('No files selected');
            }
            else {
                $self->_open_with_system_app( \@paths );
                $m->set_message( 'Opened ' . scalar(@paths) . ' item(s)' );
            }
        }
        elsif ( $k eq 'd' ) {
            $m->flag_delete_current;
            $m->move_down;
        }
        elsif ( $k eq 'x' ) {
            my $count = scalar grep { $_->del_flag } @{ $m->entries };
            if ( !$count ) {
                $m->set_message('No deletions flagged');
            }
            else {
                my $ok = Deed::Input::prompt_yes_no(
                    "Delete $count item(s)?",
                    rows => $self->{rows}
                );
                if ($ok) {
                    my $deleted = $m->delete_flagged_entries;
                    $m->set_message(
                        'Deleted ' . scalar(@$deleted) . ' item(s)' );
                }
                else {
                    $m->set_message('Delete canceled');
                }
            }
        }
        elsif ( $k eq 'C' ) {
            my $dest = Deed::Input::prompt_line(
                'Copy to directory',
                default       => $m->cwd,
                rows          => $self->{rows},
                path_complete => 1,
            );
            if ( !defined $dest || $dest eq '' ) {
                $m->set_message('Copy canceled');
            }
            else {
                my $copied = $m->copy_marked_or_current_to($dest);
                $m->set_message( 'Copied ' . scalar(@$copied) . ' item(s)' );
            }
        }
        elsif ( $k eq 'R' ) {
            my $dest = Deed::Input::prompt_line(
                'Rename to',
                default       => $m->cwd,
                rows          => $self->{rows},
                path_complete => 1,
            );
            if ( !defined $dest || $dest eq '' ) {
                $m->set_message('Rename canceled');
            }
            else {
                my $renamed = $m->rename_marked_or_current_to($dest);
                $m->set_message( 'Renamed ' . scalar(@$renamed) . ' item(s)' );
            }
        }
        elsif ( $k eq '+' ) {
            my $name = Deed::Input::prompt_line( 'Create directory',
                rows => $self->{rows} );
            if ( !defined $name || $name eq '' ) {
                $m->set_message('Create directory canceled');
            }
            else {
                my $path = $m->make_directory($name);
                $m->set_message("Created $path");
            }
        }
        elsif ( $k eq 'g' ) {
            $m->reload;
            $m->set_message('Refreshed');
        }
        elsif ( $k eq 'q' ) {
            $self->{quit} = 1;
        }
        else {
            $m->set_message("Unimplemented key: $k");
        }
    }

    sub _dispatch_g_command {
        my ( $self, $k ) = @_;
        my $m = $self->{model};

        if ( $k eq 'g' ) {
            $m->move_top;
        }
        elsif ( $k eq 'r' ) {
            $m->reload;
            $m->set_message('Refreshed');
        }
        elsif ( $k eq 'p' ) {
            my $before = $m->location_snapshot;
            my $dest = Deed::Input::prompt_line(
                'Go to path',
                default       => $m->cwd,
                rows          => $self->{rows},
                path_complete => 1,
            );
            if ( !defined $dest || $dest eq '' ) {
                $m->set_message('Jump canceled');
            }
            else {
                my ( $kind, $path ) = $m->jump_to_path($dest);
                $self->_maybe_record_jump($before);
                if ( $kind eq 'dir' ) {
                    $m->set_message($path);
                }
                else {
                    $m->set_message( 'Found file: ' . $m->current_entry->name );
                }
            }
        }
        else {
            $m->set_message("Unimplemented key: g$k");
        }
    }

    sub _edit_file {
        my ( $self, $path ) = @_;
        $self->_cleanup;
        system( $self->{editor}, $path );
        ReadMode('raw');
        $self->_resize;
    }

    sub _selected_paths {
        my ($self)  = @_;
        my $m       = $self->{model};
        my @entries = @{ $m->marked_entries };
        @entries = ( $m->current_entry ) unless @entries;
        my @paths = map { $_->path } grep { defined } @entries;
        return \@paths;
    }

    sub _run_shell_command {
        my ( $self, $cmd, $paths ) = @_;
        my $shell    = $ENV{SHELL} || '/bin/sh';
        my $full_cmd = join ' ', $cmd,
          map { Deed::Util::shell_quote($_) } @$paths;

        $self->_cleanup;
        my $rc = system( $shell, '-lc', $full_cmd );
        ReadMode('raw');
        $self->_resize;

        die "system($shell): $!" if $rc == -1;
        die "shell command exited with status " . ( $rc >> 8 )
          if $rc & 127 == 0 && ( $rc >> 8 ) != 0;
        die "shell command died from signal " . ( $rc & 127 ) if $rc & 127;
    }

    sub _open_with_system_app {
        my ( $self, $paths ) = @_;
        die 'no paths to open' unless $paths && @$paths;

        my $run = sub {
            my (@cmd) = @_;
            my $rc    = system(@cmd);
            my $prog  = $cmd[0];
            die "system($prog): $!" if $rc == -1;
            die "$prog exited with status " . ( $rc >> 8 )
              if $rc & 127 == 0 && ( $rc >> 8 ) != 0;
            die "$prog died from signal " . ( $rc & 127 ) if $rc & 127;
        };

        my $err;
        $self->_cleanup;
        eval {
            if ( $^O eq 'darwin' ) {
                $run->( 'open', @$paths );
            }
            elsif ( $^O eq 'MSWin32' ) {
                for my $path (@$paths) {
                    $run->( 'cmd', '/c', 'start', '', $path );
                }
            }
            else {
                for my $path (@$paths) {
                    $run->( 'xdg-open', $path );
                }
            }
            1;
        } or do {
            $err = $@ || 'unknown error';
        };
        ReadMode('raw');
        $self->_resize;

        die $err if defined $err && length $err;
        return 1;
    }

    sub _resize {
        my ($self) = @_;
        my ( $cols, $rows ) = GetTerminalSize(*STDOUT);
        $cols ||= 80;
        $rows ||= 24;
        $self->{cols} = $cols;
        $self->{rows} = $rows;
        $self->{model}->set_screen_rows($rows);
    }

    sub _draw {
        my ($self) = @_;
        print $self->{view}->render(
            $self->{model},
            cols => $self->{cols},
            rows => $self->{rows}
        );
    }

    sub _cleanup {
        ReadMode('restore');
        print "\e[0m\e[?25h\e[2J\e[H";
    }
}

package Deed::CLI {
    use strict;
    use warnings;

    sub parse_args {
        my (@args) = @_;
        my %opts;

        while ( @args && $args[0] =~ /\A--/ ) {
            my $arg = shift @args;
            if ( $arg eq '--cwd-file' ) {
                die "--cwd-file requires a path\n" unless @args;
                $opts{cwd_file} = shift @args;
            }
            elsif ( $arg eq '--help' ) {
                $opts{help} = 1;
            }
            else {
                die "unknown option: $arg\n";
            }
        }

        die "too many arguments\n"     if @args > 1;
        $opts{start_dir} = shift @args if @args;
        return \%opts;
    }

    sub write_cwd_file {
        my ( $path, $cwd ) = @_;
        open my $fh, '>:raw', $path or die "open($path): $!";
        print {$fh} $cwd, "\n";
        close $fh or die "close($path): $!";
        return $path;
    }

    sub print_usage {
        print <<'EOF';
Usage: deed [--cwd-file FILE] [DIRECTORY]

  --cwd-file FILE  Write the final browsed directory to FILE on exit.
  --help           Show this help text.
EOF
    }
}

package main {
    use strict;
    use warnings;

    unless (caller) {
        my $opts = eval { Deed::CLI::parse_args(@ARGV) };
        if ($@) {
            print STDERR 'Error: ' . Deed::Util::fmt_error($@) . "\n";
            Deed::CLI::print_usage();
            exit 2;
        }

        if ( $opts->{help} ) {
            Deed::CLI::print_usage();
            exit 0;
        }

        my $app = Deed::App->new(
            defined( $opts->{start_dir} )
            ? ( cwd => $opts->{start_dir} )
            : ()
        );
        my $status = $app->run;

        if ( defined $opts->{cwd_file} ) {
            Deed::CLI::write_cwd_file( $opts->{cwd_file}, $app->{model}->cwd );
        }

        exit $status;
    }
}

__END__

=head1 NAME

deed - DEED Edits Every Directory

=head1 SYNOPSIS

    deed [--cwd-file FILE] [DIRECTORY]

=head1 DESCRIPTION

Deed is a terminal directory editor inspired by Emacs' C<dired> and
similar historical programs of that name. It also takes inspiration
from C<vifm>, C<ranger>, and others of that ilk. It shows the current
directory, lets you move through entries, open files in your editor,
copy or rename selections, create directories, and flag items for
deletion. The listing includes C<.> and C<..> so you can act on the
current or parent directory directly, including with C<o>.

If the I<DIRECTORY> argument is omitted, C<deed> starts in the
current working directory.  While you browse, C<deed> changes its
own process working directory to the directory currently shown on
screen, to enable natural use of various commands like C<!> (run
shell command), about which see more below.

Although it started life inspired by the author's heavy historical
usage of the Emacs implementation of this concept, its keybindings
are currently more C<vi>-inspired.

=head1 KEYS

=over

=item * C<j> / down arrow

Move to the next entry.

=item * C<k> / up arrow

Move to the previous entry.

=item * C<RET>

Enter a directory or open the current file in C<$VISUAL>, C<$EDITOR>,
or C<vi>.

=item * C<o>

Open marked entries, or the current entry if nothing is marked, in the
system default application. Because C<.> and C<..> are shown in the
listing, you can use C<o> on them to open the current or parent
directory.

=item * C<Ctrl-F> / C<Ctrl-B>

Page down or page up.

=item * C<Ctrl-O>

Jump back to an older point in the jump list.

=item * C<gg> / C<G>

Jump to the first or last entry in the listing.

=item * C<gr> / C<gp>

Refresh the listing or jump to a path.

=item * C<^>

Go to the parent directory.

=item * C</>

Search case-insensitively for a file or directory name substring
in the current listing.

=item * C<n>

Jump to the next match for the previous search.

=item * C<m>, C<u>, C<U>, C<t>

Mark the current entry, unmark the current entry, unmark all marked
entries, or toggle marked entries.

=item * C<!>

Run a shell command on marked entries, or on the current entry if
nothing is marked.

=item * C<d>, C<x>

Flag the current entry for deletion, then execute flagged deletions.

=item * C<C>, C<R>, C<+>

Copy, rename, or create a directory. In the copy and rename prompts,
press C<Tab> to complete pathnames.

=item * C<q>

Quit.

=back

=head1 Known Limitations

There exists a known limitation that, although C<deed> changes its
own process's C<$CWD> as it operates, it cannot change the current
working directory of the calling process (i.e., the UNIX shell).
Therefore, when you exit C<deed>, you will "awake" once again in
the directory where you first invoked it, no matter how much movement
occurred during your session.

This is because an external program cannot directly change the
working directory of the parent shell that launched it. The workaround
is as follows: to land in the final browsed directory after deed
exits, wrap it in a shell function that uses C<--cwd-file>:

    deed() {
        local tmp status dir
        tmp=$(mktemp "${TMPDIR:-/tmp}/deed.cwd.XXXXXX") || return
        command deed --cwd-file "$tmp" "$@"
        status=$?
        if [ -s "$tmp" ]; then
            dir=$(cat "$tmp")
            [ -n "$dir" ] && builtin cd -- "$dir"
        fi
        rm -f "$tmp"
        return $status
    }

=head1 AUTHOR

Richard Loveland L<mailto:r@rmloveland.com>

=head1 LICENSE

This software is copyright (c) 2026 by Rich Loveland

This is free software; you can redistribute it and/or modify it
under the same terms as the Perl 5 programming language system
itself.

=cut
