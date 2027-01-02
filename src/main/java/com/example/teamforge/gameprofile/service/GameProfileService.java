package com.example.teamforge.gameprofile.service;

import com.example.teamforge.common.exception.BusinessException;
import com.example.teamforge.common.exception.ErrorCode;
import com.example.teamforge.gameprofile.dto.request.GameProfileListRequest;
import com.example.teamforge.gameprofile.dto.response.GameProfileListResponse;
import com.example.teamforge.gameprofile.dto.GameProfileListRow;
import com.example.teamforge.gameprofile.dto.GameProfilePositionRow;
import com.example.teamforge.common.dto.SortDirection;
import com.example.teamforge.gameprofile.dto.response.GameProfilePageResponse;
import com.example.teamforge.gameprofile.dto.request.GameProfileRequest;
import com.example.teamforge.gameprofile.dto.response.GameProfileResponse;
import com.example.teamforge.gameprofile.entity.CardSettings;
import com.example.teamforge.gameprofile.entity.Game;
import com.example.teamforge.gameprofile.entity.GameProfile;
import com.example.teamforge.gameprofile.entity.Position;
import com.example.teamforge.participant.entity.Participant;
import com.example.teamforge.gameprofile.repository.GameProfileRepository;
import com.example.teamforge.participant.repository.ParticipantRepository;
import lombok.RequiredArgsConstructor;
import org.springframework.stereotype.Service;
import org.springframework.data.domain.Page;
import org.springframework.data.domain.PageRequest;
import org.springframework.transaction.annotation.Transactional;

import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Optional;
import java.util.UUID;
import java.util.Set;
import java.util.stream.Collectors;

@Service
@RequiredArgsConstructor
@Transactional(readOnly = true)
public class GameProfileService {
    private final ParticipantRepository participantRepository;
    private final GameProfileRepository gameProfileRepository;
    private final CharacterCatalog characterCatalog;

    public GameProfilePageResponse findAll(GameProfileListRequest request) {
        int page = request.getPage();
        int size = request.getSize();
        if (page < 0 || size < 1 || size > 100 || (long) page * size > Integer.MAX_VALUE) {
            throw new BusinessException(ErrorCode.INVALID_REQUEST);
        }
        Page<GameProfileListRow> rows = gameProfileRepository.findActiveList(request.getGame(),
                searchPattern(request.getKeyword()), request.getPosition(),
                request.getSortBy() == GameProfileListRequest.SortBy.SCORE,
                request.getDirection() == SortDirection.DESC, PageRequest.of(page, size));
        if (rows.isEmpty()) {
            return new GameProfilePageResponse(List.of(), page, size, rows.getTotalElements(), rows.getTotalPages());
        }
        List<UUID> ids = rows.getContent().stream().map(row -> row.profile().getId()).toList();
        Map<UUID, Set<Position>> positions = gameProfileRepository.findPositionsByProfileIds(ids).stream()
                .collect(Collectors.groupingBy(GameProfilePositionRow::profileId,
                        Collectors.mapping(GameProfilePositionRow::position, Collectors.toSet())));
        Page<GameProfileListResponse> result = rows.map(row ->
                GameProfileListResponse.from(row.profile(), row.name(),
                        positions.getOrDefault(row.profile().getId(), Set.of())));
        return GameProfilePageResponse.from(result);
    }

    private String searchPattern(String keyword) {
        if (keyword == null) return null;
        String escaped = keyword.toLowerCase(Locale.ROOT).replace("!", "!!")
                .replace("%", "!%").replace("_", "!_");
        return "%" + escaped + "%";
    }

    public GameProfileResponse findByParticipantIdAndGame(UUID participantId, Game game) {
        participantRepository.findByIdAndDeletedAtIsNull(participantId)
                .orElseThrow(() -> new BusinessException(ErrorCode.RESOURCE_NOT_FOUND));
        return GameProfileResponse.from(gameProfileRepository.findByParticipantIdAndGame(participantId, game)
                .orElseThrow(() -> new BusinessException(ErrorCode.GAME_PROFILE_NOT_FOUND)));
    }

    @Transactional
    public UpsertResult upsert(UUID participantId, Game game, GameProfileRequest request) {
        Participant participant = participantRepository.findById(participantId)
                .orElseThrow(() -> new BusinessException(ErrorCode.RESOURCE_NOT_FOUND));
        if (!participant.active()) throw new BusinessException(ErrorCode.PARTICIPANT_DELETED);
        if (request.manualRank() != null && request.manualScore() != null) {
            throw new BusinessException(ErrorCode.INVALID_MANUAL_RANK);
        }

        CardSettings settings = request.cardSettings();
        if (settings != null && settings.characterId() != null && !characterCatalog.contains(game, settings.characterId())) {
            throw new BusinessException(ErrorCode.INVALID_REQUEST);
        }
        Optional<GameProfile> existing = gameProfileRepository.findByParticipantIdAndGame(participantId, game);
        GameProfile profile;
        boolean created = existing.isEmpty();
        if (created) {
            profile = gameProfileRepository.save(new GameProfile(participantId, game, request.accountId(),
                    0, request.manualScore(), request.preferredPositions()));
        } else {
            profile = existing.orElseThrow();
            profile.update(request.accountId(), request.manualScore(), request.preferredPositions());
        }
        if (request.manualRank() != null) profile.overrideRank(request.manualRank());
        if (settings != null) profile.changeCardSettings(settings);
        return new UpsertResult(GameProfileResponse.from(profile), created);
    }

    public record UpsertResult(GameProfileResponse profile, boolean created) {}
}
