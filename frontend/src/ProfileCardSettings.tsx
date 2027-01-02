import { useState } from 'react';
import type { CardSettings, Character, Game } from './domain';
import './ProfileCardSettings.css';

export function CardArtwork({ character }: { character: Character }) {
  const [failed, setFailed] = useState(false);
  if (failed) return null;
  return <img className="card-artwork" src={character.imageUrl} alt="" loading="lazy"
    referrerPolicy="no-referrer" onError={() => setFailed(true)} />;
}

export function CatalogError({ retry }: { retry: () => void }) {
  return <div role="alert" className="form-error catalog-error">
    캐릭터 목록을 불러오지 못했습니다.
    <button type="button" className="secondary" onClick={retry}>캐릭터 다시 불러오기</button>
  </div>;
}

type Props = {
  game: Game;
  catalog: { data: Character[] | null; loading: boolean; error: unknown };
  retry: () => void;
  value?: CardSettings | null;
  onChange: (settings: CardSettings) => void;
};

export default function ProfileCardSettings({ game, catalog, retry, value, onChange }: Props) {
  const [query, setQuery] = useState('');
  const term = query.trim().toLowerCase();
  const label = game === 'LOL' ? '챔피언' : '영웅';
  const selected = catalog.data?.find(item => item.id === value?.characterId);
  const matches = catalog.data?.filter(item => item.name.toLowerCase().includes(term)
    || item.id.toLowerCase().includes(term));

  return <fieldset className="card-settings">
    <legend>카드 꾸미기</legend>
    {catalog.loading && <p role="status">캐릭터 목록을 불러오는 중…</p>}
    {catalog.error != null && <CatalogError retry={retry} />}
    {catalog.data && <>
      <div className="card-preview">
        {selected && <CardArtwork key={selected.id} character={selected} />}
        <strong>{selected?.name ?? value?.characterId ?? '그림 없음'}</strong>
        {value?.characterId && <button type="button" className="secondary"
          onClick={() => onChange({ characterId: null })}>그림 제거</button>}
      </div>
      <label>{label} 검색
        <input type="search" value={query} placeholder="이름 또는 영문 ID" onChange={event => setQuery(event.target.value)} />
      </label>
      <div className="character-choices" role="group" aria-label={label + ' 선택'}>
        {matches?.map(item => <button type="button" key={item.id} aria-pressed={item.id === selected?.id}
          onClick={() => onChange({ characterId: item.id })}>
          {item.name}
        </button>)}
        {!matches?.length && <span>검색 결과가 없습니다.</span>}
      </div>
    </>}
  </fieldset>;
}
