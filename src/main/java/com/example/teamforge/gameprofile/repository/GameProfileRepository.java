package com.example.teamforge.gameprofile.repository;

import com.example.teamforge.gameprofile.dto.GameProfileListRow;
import com.example.teamforge.gameprofile.dto.GameProfilePositionRow;
import com.example.teamforge.gameprofile.entity.Game;
import com.example.teamforge.gameprofile.entity.GameProfile;
import com.example.teamforge.gameprofile.entity.Position;
import org.springframework.data.domain.Page;
import org.springframework.data.domain.Pageable;
import org.springframework.data.jpa.repository.JpaRepository;
import org.springframework.data.jpa.repository.Query;
import org.springframework.data.repository.query.Param;
import jakarta.persistence.LockModeType;
import org.springframework.data.jpa.repository.Lock;

import java.util.List;
import java.util.Optional;
import java.util.UUID;

public interface GameProfileRepository extends JpaRepository<GameProfile, UUID> {
    Optional<GameProfile> findByParticipantIdAndGame(UUID participantId, Game game);

    /** 컬렉션 조인 없이 프로필 행을 먼저 잠근다. 참가자 행을 잠근 이후에 호출한다. */
    @Lock(LockModeType.PESSIMISTIC_WRITE)
    @Query("select g from GameProfile g where g.participantId in :ids and g.game = :game order by g.participantId")
    List<GameProfile> findAllForMatchConfirmation(@Param("ids") List<UUID> ids, @Param("game") Game game);

    /** 편성 대상 10명의 해당 게임 프로필과 선호 포지션을 일괄 조회한다. */
    @Query("select distinct g from GameProfile g left join fetch g.preferredPositions "
            + "where g.participantId in :participantIds and g.game = :game")
    List<GameProfile> findAllWithPositionsByParticipantIdsAndGame(
            @Param("participantIds") List<UUID> participantIds, @Param("game") Game game);

    @Query(value = """
            select new com.example.teamforge.gameprofile.dto.GameProfileListRow(g, p.name)
            from GameProfile g join Participant p on p.id = g.participantId
            where p.deletedAt is null and g.game = :game
              and (:keyword is null or lower(p.name) like :keyword escape '!')
              and (:position is null or :position member of g.preferredPositions)
            order by case when :byScore = true and :descending = false then coalesce(g.manualScore, g.baseScore) end asc,
                     case when :byScore = true and :descending = true then coalesce(g.manualScore, g.baseScore) end desc,
                     case when :byScore = false and :descending = false then p.name end asc,
                     case when :byScore = false and :descending = true then p.name end desc,
                     p.id asc
            """, countQuery = """
            select count(g) from GameProfile g join Participant p on p.id = g.participantId
            where p.deletedAt is null and g.game = :game
              and (:keyword is null or lower(p.name) like :keyword escape '!')
              and (:position is null or :position member of g.preferredPositions)
            """)
    Page<GameProfileListRow> findActiveList(@Param("game") Game game, @Param("keyword") String keyword,
                                           @Param("position") Position position, @Param("byScore") boolean byScore,
                                           @Param("descending") boolean descending, Pageable pageable);

    /** 페이지에 포함된 프로필의 선호 포지션만 일괄 조회한다. */
    @Query("""
            select new com.example.teamforge.gameprofile.dto.GameProfilePositionRow(g.id, pos)
            from GameProfile g join g.preferredPositions pos where g.id in :ids
            """)
    List<GameProfilePositionRow> findPositionsByProfileIds(@Param("ids") List<UUID> ids);
}
