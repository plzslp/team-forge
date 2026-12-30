package com.example.teamforge.participant.dto.request;

import com.example.teamforge.common.dto.SortDirection;
import io.swagger.v3.oas.annotations.media.Schema;
import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotNull;
import lombok.Getter;
import lombok.Setter;

/** 참여자 목록 조회의 쿼리 파라미터와 검증 규칙을 정의한다. */
@Getter
@Setter
public class ParticipantPageRequest {

    @NotNull
    @Min(0)
    @Schema(description = "0부터 시작하는 페이지 번호", defaultValue = "0", minimum = "0")
    private Integer page = 0;

    @NotNull
    @Min(1)
    @Max(100)
    @Schema(description = "페이지 크기", defaultValue = "20", minimum = "1", maximum = "100")
    private Integer size = 20;

    @NotNull
    @Schema(description = "정렬 방향. 동률은 참가자 ID 오름차순", defaultValue = "ASC")
    private SortDirection direction = SortDirection.ASC;
}
