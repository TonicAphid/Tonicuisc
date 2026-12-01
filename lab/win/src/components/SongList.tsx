import { MusicNote2Regular } from '@fluentui/react-icons';
import type { Song } from '../types';
import { EmptyState, ErrorState, LoadingRows } from './StateViews';
import SongRow from './SongRow';

interface Props {
  items: Song[];
  loading?: boolean;
  error?: string | null;
  onRetry?: () => void;
  emptyTitle?: string;
  emptyHint?: string;
  showFavorite?: boolean;
  onRemove?: (song: Song) => void;
  removeLabel?: string;
}

export default function SongList({
  items,
  loading = false,
  error = null,
  onRetry,
  emptyTitle = '这里还没有歌',
  emptyHint,
  showFavorite = false,
  onRemove,
  removeLabel,
}: Props) {
  if (loading && items.length === 0) {
    return <LoadingRows rows={7} />;
  }

  if (error && items.length === 0) {
    return <ErrorState message={error} onRetry={onRetry} />;
  }

  if (items.length === 0) {
    return <EmptyState icon={<MusicNote2Regular />} title={emptyTitle} hint={emptyHint} />;
  }

  return (
    <div className="song-list">
      {items.map((song, index) => (
        <SongRow
          key={`${song.id}-${index}`}
          song={song}
          index={index}
          queue={items}
          showFavorite={showFavorite}
          onRemove={onRemove}
          removeLabel={removeLabel}
        />
      ))}
    </div>
  );
}
