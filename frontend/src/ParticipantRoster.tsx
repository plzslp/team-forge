import { useEffect, useState } from 'react';
import { ArrowDown, ArrowUp, ArrowUpDown, Check, Pencil, Plus, Search } from 'lucide-react';
import { errorMessage } from './api';
import { positionLabels, positions, type Game, type Page, type Participant, type Position, type ProfileSummary } from './domain';
import PageControls from './PageControls';
import RankBadge from './RankBadge';
import { useQuery } from './useQuery';
import './ParticipantRoster.css';
import type { Character } from './domain';
import { CardArtwork, CatalogError } from './ProfileCardSettings';

type Props = {
  catalog: ReturnType<typeof useQuery<Character[]>>;
  retryCatalog: () => void;
  game: Game;
  managing: boolean;
  selected: ProfileSummary[];
  revision: number;
  busy: boolean;
  onToggle: (profile: ProfileSummary) => void;
  onEdit: (participant?: Participant) => void;
};

export default function ParticipantRoster({
  game, managing, selected, revision, busy, onToggle, onEdit, catalog, retryCatalog,
}: Props) {
  const [directory, setDirectory] = useState(false);
  const [keyword, setKeyword] = useState('');
  const [position, setPosition] = useState<Position | ''>('');
  const [page, setPage] = useState(0);
  const [directorySort, setDirectorySort] = useState('NAME:ASC');
  const [profileSort, setProfileSort] = useState('NAME:ASC');
  const [retry, setRetry] = useState(0);
  const allParticipants = managing && directory;
  const sort = allParticipants ? directorySort : profileSort;
  const [sortBy, direction] = sort.split(':');
  const query = new URLSearchParams({ page: String(page), size: '10', direction });
  if (!allParticipants) {
    query.set('sortBy', sortBy);
    query.set('game', game);
    if (keyword.trim()) query.set('keyword', keyword.trim());
    if (position) query.set('position', position);
  }
  const path = `/api/${allParticipants ? 'participants' : 'game-profiles'}?${query}`;
  const { data, error, loading } = useQuery<Page<Participant | ProfileSummary>>(path, revision + retry);

  useEffect(() => {
    if (data && page >= data.totalPages && page > 0) setPage(Math.max(0, data.totalPages - 1));
  }, [data, page]);

  function sortButton(field: 'NAME' | 'SCORE', label: string) {
    const active = field === sortBy;
    const ascending = direction === 'ASC';
    const Icon = !active ? ArrowUpDown : ascending ? ArrowUp : ArrowDown;
    const nextDirection = active ? (ascending ? 'DESC' : 'ASC') : 'DESC';
    const name = field === 'NAME' ? '참가자 이름' : '점수';
    const current = active ? (ascending ? '오름차순' : '내림차순') : '정렬 안 함';
    return (
      <button type="button" className="sort-button" aria-pressed={active}
        aria-label={`${name} 정렬, 현재 ${current}`}
        onClick={() => {
          const setSort = allParticipants ? setDirectorySort : setProfileSort;
          setSort(`${field}:${nextDirection}`);
          setPage(0);
        }}>
        {label}<Icon size={13} aria-hidden="true" />
      </button>
    );
  }

  return (
    <section className="roster" aria-label={managing ? '참가자 목록' : '참가자 선택'}>
      <div className="roster-caption">
        <strong>참가자 목록</strong>
        {data && <small>{data.totalElements}명</small>}
        <button type="button" className="text-button" disabled={busy} onClick={() => onEdit()}>
          <Plus size={16} />참가자 등록
        </button>
      </div>
      {managing && (
        <div className="filters roster-views" aria-label="참가자 보기">
          <button className={directory ? 'filter' : 'filter on'} aria-pressed={!directory}
            onClick={() => { setDirectory(false); setPage(0); }}>게임 프로필</button>
          <button className={directory ? 'filter on' : 'filter'} aria-pressed={directory}
            onClick={() => { setDirectory(true); setPage(0); }}>전체 참가자</button>
        </div>
      )}
      <div className="roster-tools">
        {!allParticipants && <div className="searchbox">
          <Search size={18} />
          <input aria-label="참가자 검색" placeholder="닉네임 검색" maxLength={20} value={keyword}
            onChange={event => { setKeyword(event.target.value); setPage(0); }} />
        </div>}
        <div className="sort-options" role="group" aria-label="정렬 기준">
          {sortButton('NAME', '이름')}
          {!allParticipants && sortButton('SCORE', '점수')}
        </div>
      </div>
      {!allParticipants && (
        <div className="filters" aria-label="포지션 필터">
          {(['', ...positions[game]] as const).map(item => (
            <button key={item} className={position === item ? 'filter on' : 'filter'}
              aria-pressed={position === item} onClick={() => { setPosition(item); setPage(0); }}>
              {item ? positionLabels[item] : '전체'}
            </button>
          ))}
        </div>
      )}
      {!allParticipants && catalog.error != null && <CatalogError retry={retryCatalog} />}
      <div className={allParticipants ? 'players directory' : 'players'} aria-busy={loading}>
        {loading && <p className="empty" role="status">참가자를 불러오는 중…</p>}
        {error != null && <div className="empty" role="alert">{errorMessage(error)}
          <button className="secondary retry" onClick={() => setRetry(value => value + 1)}>다시 불러오기</button>
        </div>}
        {data?.content.length === 0 && <p className="empty">
          {allParticipants ? '등록한 참가자가 없습니다.' : keyword || position
            ? '조건에 맞는 참가자가 없습니다.' : '이 게임에 등록된 프로필이 없습니다.'}
        </p>}
        {data?.content.map(row => {
          const profile = 'participantId' in row ? row : null;
          const settings = profile?.cardSettings;
          const character = catalog.data?.find(item => item.id === settings?.characterId);
          const participant = { id: 'id' in row ? row.id : row.participantId, name: row.name };
          const picked = selected.some(item => item.participantId === participant.id);
          const appliedRank = profile?.manualRank ?? (profile?.manualScore == null ? profile?.riotRank : null);
          return <div className="player-card" key={participant.id}>
            <button type="button" className="player"
              disabled={busy} aria-pressed={managing ? undefined : picked}
              aria-label={`${row.name} ${managing ? '수정' : picked ? '선택 해제' : '선택'}`}
              aria-describedby={profile ? `player-detail-${participant.id}` : undefined}
              onClick={() => { if (managing) onEdit(participant); else if (profile) onToggle(profile); }}>
              {character && <CardArtwork key={character.id} character={character} />}
              <span className="player-info"><strong>{row.name}</strong>
                {profile?.accountId && <small>{profile.accountId}</small>}
              </span>
              {profile && <span className="player-detail" id={`player-detail-${participant.id}`}>
                <span className="tier">
                  {appliedRank?.tier ? <RankBadge game={game} tier={appliedRank.tier} division={appliedRank.division} />
                    : profile.manualScore != null ? '수동 점수' : appliedRank ? '언랭크' : '미지정'}
                  <strong>{profile.effectiveScore.toLocaleString()} PT</strong>
                </span>
                <span className="player-role">{profile.preferredPositions.map(item => positionLabels[item]).join(' · ')}
                  {character && <span className="character-name"> / {character.name}</span>}
                </span>
              </span>}
              {managing ? <span className="edit-action"><Pencil size={14} /><span>수정</span></span>
                : <span className="checkbox">{picked && <Check size={13} />}</span>}
            </button>
            {!managing && <button type="button" className="roster-edit" aria-label={`${row.name} 수정`} title="프로필 수정"
              disabled={busy} onClick={() => onEdit(participant)}><Pencil size={16} aria-hidden="true" /></button>}
          </div>;
        })}
      </div>
      {data && <PageControls page={page} totalPages={data.totalPages} onPage={setPage} />}
    </section>
  );
}
