/* Compact coordinate table + dynamic hud%03d.png formatter (saves ~5.8 KiB .rodata). */
static const unsigned char advances[]={51,30,45,47,45,47,49,41,50,49,44,26,38,40,39,41,42,35,43,42};
enum { R_wifi,R_bt,R_lamp,R_bars,R_cell,R_battery,R_unit0,R_unit1,R_mode0,R_mode1,R_mode2,R_mode3,R_mode4,R_mode5,R_mode6,R_status0,R_status1,R_status2,R_status3,R_status4,R_status5,R_status6,R_suffix0,R_suffix1,R_num0,R_num1,R_num2,R_num3,R_num4,R_num5,R_num6,R_num7,R_num8,R_num9,R_num10,R_time0,R_time1,R_time2,R_time3,R_time4,R_time5,R_time6,R_time7,R_time8,R_time9,R_time10,R_time11,R_speed780,R_speed781,R_speed782,R_speed783,R_speed784,R_speed785,R_speed786,R_speed787,R_speed788,R_speed789,R_speed670,R_speed671,R_speed672,R_speed673,R_speed674,R_speed675,R_speed676,R_speed677,R_speed678,R_speed679,R_regen,R_silver0,R_silver1,R_silver2,R_silver3,R_silver4,R_silver5,R_silver6,R_silver7,R_rimE0,R_rimE1,R_rimE2,R_rimE3,R_rimE4,R_rimE5,R_rimE6,R_rimE7,R_rimE8,R_rimE9,R_rimE10,R_rimE11,R_rimE12,R_rimE13,R_rimD0,R_rimD1,R_rimD2,R_rimD3,R_rimD4,R_rimD5,R_rimD6,R_rimD7,R_rimD8,R_rimD9,R_rimD10,R_rimD11,R_rimD12,R_rimD13,R_rimS0,R_rimS1,R_rimS2,R_rimS3,R_rimS4,R_rimS5,R_rimS6,R_rimS7,R_rimS8,R_rimS9,R_rimS10,R_rimS11,R_rimS12,R_rimS13,R_rimX0,R_rimX1,R_rimX2,R_rimX3,R_rimX4,R_rimX5,R_rimX6,R_rimX7,R_rimX8,R_rimX9,R_rimX10,R_rimX11,R_rimX12,R_rimX13,R_side10,R_side11,R_side00,R_side01,R_slashE,R_slashD,R_slashS,R_slashX,R_bounce0,R_bounce1,R_bounce2,R_bounce3,R_bounce4,R_bounce5,R_bounce6,R_glow0,R_glow1,R_glow2,R_glow3,R_glow4,R_glow5,R_glow6 };
static const int16_t tile_xy[154][2] = {
    {175,7},{195,7},{211,7},{450,7},{426,7},{171,247},{220,168},{192,168},
    {123,242},{123,242},{123,242},{123,242},{123,242},{123,242},{123,242},{233,6},
    {233,6},{233,6},{233,6},{233,6},{233,6},{233,6},{0,0},{0,0},
    {0,0},{0,0},{0,0},{0,0},{0,0},{0,0},{0,0},{0,0},
    {0,0},{0,0},{0,0},{0,0},{0,0},{0,0},{0,0},{0,0},
    {0,0},{0,0},{0,0},{0,0},{0,0},{0,0},{0,0},{201,85},
    {201,85},{201,85},{201,85},{201,85},{201,85},{201,85},{201,85},{201,85},
    {201,85},{201,85},{201,85},{201,85},{201,85},{201,85},{201,85},{201,85},
    {201,85},{201,85},{201,85},{124,91},{146,181},{136,150},{135,117},{136,86},
    {147,59},{167,40},{194,31},{226,30},{249,20},{264,25},{279,32},{292,41},
    {304,52},{314,65},{321,79},{326,94},{329,110},{329,126},{326,142},{320,157},
    {312,172},{302,185},{249,20},{264,25},{279,32},{292,41},{304,52},{314,65},
    {321,79},{326,94},{329,110},{329,126},{326,142},{320,157},{312,172},{302,185},
    {249,20},{264,25},{279,32},{292,41},{304,52},{314,65},{321,79},{326,94},
    {329,110},{329,126},{326,142},{320,157},{312,172},{302,185},{249,20},{264,25},
    {279,32},{292,41},{304,52},{314,65},{321,79},{326,94},{329,110},{329,126},
    {326,142},{320,157},{312,172},{302,185},{0,26},{0,26},{458,26},{452,26},
    {186,0},{186,0},{186,0},{186,0},{119,240},{119,240},{119,240},{119,240},
    {119,240},{119,240},{119,240},{112,235},{112,235},{112,235},{112,235},{112,235},
    {112,235},{112,235},
};
static const char *tile_path(int id) {
    static char buf[40] = PFX "hud000.png";
    _Static_assert(sizeof(PFX "hud") - 1u == 25u, "tile_path prefix");
    buf[25] = (char)('0' + (id / 100) % 10);
    buf[26] = (char)('0' + (id / 10) % 10);
    buf[27] = (char)('0' + id % 10);
    return buf;
}
