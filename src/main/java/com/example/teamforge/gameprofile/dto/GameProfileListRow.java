package com.example.teamforge.gameprofile.dto;

import com.example.teamforge.gameprofile.entity.GameProfile;

/** 정렬에 사용한 프로필과 참여자 이름을 같은 조회에서 가져온다. */
public record GameProfileListRow(GameProfile profile, String name) {}
